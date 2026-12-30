-- Local test fixture quote consumer (WP-01 standalone/first Shipping scope).
local QUOTE_EXPIRY_MS = 1000
local SHOP_PERMISSION = "demo.shop.view"

local running = true
local activeTimer = nil
local subscription = nil
local commandRegistered = false

local function clearActiveTimer()
    if activeTimer ~= nil then
        local handle = activeTimer
        activeTimer = nil
        Forma.Timers.Clear(handle)
    end
end

local listener = Forma.Events.On("quote.ready", function(item)
    Forma.Log.Info("Quote displayed: " .. item.sku .. " costs " .. tostring(item.price))
end)
assert(listener.success, listener.message)
subscription = listener.data

local registered = Forma.Commands.Register("quote", {
    description = "Display a timed price quote for an item",
    arguments = {
        {
            name = "sku",
            type = "string",
            description = "Catalog item SKU"
        }
    },
    execute = function(ctx)
        if not running then
            return {
                success = false,
                code = "resource_stopping",
                message = "Shop is stopping"
            }
        end

        local access = Forma.Permissions.Has(SHOP_PERMISSION)
        if not access.success then
            return access
        end
        if not access.data then
            return {
                success = false,
                code = "permission_denied",
                message = "Access denied: missing " .. SHOP_PERMISSION
            }
        end

        local sku = ctx and ctx.args and ctx.args.sku
        if type(sku) ~= "string" or sku == "" then
            return {
                success = false,
                code = "invalid_arguments",
                message = "Expected item SKU"
            }
        end

        local answer = Forma.Exports.Call("demo.catalog", "quote", sku)
        if not answer.success then
            return answer
        end
        if type(answer.data) ~= "table"
            or type(answer.data.sku) ~= "string"
            or type(answer.data.price) ~= "number"
        then
            return {
                success = false,
                code = "callback_error",
                message = "Invalid quote payload"
            }
        end

        local quotedSku = answer.data.sku
        local quotedPrice = answer.data.price

        local report = Forma.Events.Emit("quote.ready", {
            sku = quotedSku,
            price = quotedPrice
        })
        if not report.success then
            return report
        end
        if report.data and report.data.failed and report.data.failed > 0 then
            return {
                success = false,
                code = "callback_error",
                message = "Quote display failed"
            }
        end

        clearActiveTimer()
        local timer = Forma.Timers.SetTimeout(QUOTE_EXPIRY_MS, function()
            activeTimer = nil
            Forma.Log.Info("Quote expired: " .. quotedSku)
        end)
        if not timer.success then
            return timer
        end
        activeTimer = timer.data

        return {
            success = true,
            code = "ok",
            message = "Quote: " .. quotedSku .. " costs " .. tostring(quotedPrice),
            data = {
                sku = quotedSku,
                price = quotedPrice,
                expiresMs = QUOTE_EXPIRY_MS
            }
        }
    end
})
assert(registered.success, registered.message)
commandRegistered = true

assert(Forma.Resources.OnStart(function()
    running = true
    Forma.Log.Info("Shop started")
end).success)

assert(Forma.Resources.OnStop(function()
    running = false
    clearActiveTimer()
    if subscription ~= nil then
        local handle = subscription
        subscription = nil
        Forma.Events.Off(handle)
    end
    if commandRegistered then
        commandRegistered = false
        Forma.Commands.Unregister("quote")
    end
    Forma.Log.Info("Shop stopped")
end).success)

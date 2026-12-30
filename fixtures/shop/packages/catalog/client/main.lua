-- Local test fixture quote provider (WP-01 standalone/first Shipping scope).
local prices = {
    cap = 10,
    boots = 25
}

local registered = Forma.Exports.Register("quote", function(consumer, sku)
    if consumer ~= "demo.shop" then
        return {
            success = false,
            code = "permission_denied",
            message = "Unknown consumer"
        }
    end
    if type(sku) ~= "string" or sku == "" then
        return {
            success = false,
            code = "invalid_arguments",
            message = "Expected item SKU"
        }
    end
    local price = prices[sku]
    if price == nil then
        return {
            success = false,
            code = "not_found",
            message = "Unknown product: " .. sku
        }
    end
    return {
        success = true,
        code = "ok",
        message = "",
        data = {
            sku = sku,
            price = price
        }
    }
end)
assert(registered.success, registered.message)

assert(Forma.Resources.OnStart(function()
    Forma.Log.Info("Catalog started: cap=" .. tostring(prices.cap))
end).success)

assert(Forma.Resources.OnStop(function()
    Forma.Exports.Unregister("quote")
    Forma.Log.Info("Catalog stopped")
end).success)

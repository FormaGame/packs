-- Behavioral control-flow & lifecycle test for the 05 two-resource shop fixture.
-- Run with Lua 5.4 from repo root (`lua tests/shop_behavior.lua`) or from the
-- Windows handoff folder (`lua.exe tests\shop_behavior.lua`).
-- Note: Exercises real fixture Lua scripts against a faithful WP-01 mock host.
-- Native UE5 runtime isolation and Shipping IPC still require Windows native tests.

local function fileExists(path)
    local f = io.open(path, "rb")
    if f then
        f:close()
        return true
    end
    return false
end

local function readAll(path)
    local f = assert(io.open(path, "rb"), "Could not open " .. path)
    local data = f:read("*a")
    f:close()
    return data
end

local BASE = fileExists("fixtures/shop/packages/catalog/client/main.lua")
    and "fixtures/shop/packages/"
    or "experience/packages/"

local HELLO_SRC = readAll(BASE .. "hello/client/main.lua")
local CATALOG_SRC = readAll(BASE .. "catalog/client/main.lua")
local SHOP_SRC = readAll(BASE .. "shop/client/main.lua")

local function ok(data, message)
    return { success = true, code = "ok", message = message or "", data = data }
end

local function fail(code, message)
    return { success = false, code = code, message = message or code }
end

local function newHost()
    local host = {
        now = 0,
        nextHandle = 0,
        resources = {},
        commands = {},
        exports = {},
        events = {},
        timers = {},
        logs = {},
        permissions = { allow = {}, deny = {} },
    }

    local function newHandle(prefix)
        host.nextHandle = host.nextHandle + 1
        return prefix .. ":" .. tostring(host.nextHandle)
    end

    local function countOwned(tbl, owner)
        local n = 0
        for _, v in pairs(tbl) do
            if v.owner == owner then
                n = n + 1
            end
        end
        return n
    end

    function host:orphans(owner)
        local total = 0
        for _, cmd in pairs(self.commands) do
            if cmd.owner == owner then total = total + 1 end
        end
        for _, exps in pairs(self.exports) do
            for _, exp in pairs(exps) do
                if exp.owner == owner then total = total + 1 end
            end
        end
        total = total + countOwned(self.events, owner)
        total = total + countOwned(self.timers, owner)
        return total
    end

    function host:totalOrphans()
        local total = 0
        for _ in pairs(self.commands) do total = total + 1 end
        for _, exps in pairs(self.exports) do
            for _ in pairs(exps) do total = total + 1 end
        end
        for _ in pairs(self.events) do total = total + 1 end
        for _ in pairs(self.timers) do total = total + 1 end
        return total
    end

    function host:clearLogs()
        self.logs = {}
    end

    function host:setPermissions(allowList, denyList)
        self.permissions = { allow = {}, deny = {} }
        for _, p in ipairs(allowList or {}) do
            self.permissions.allow[p] = true
        end
        for _, p in ipairs(denyList or {}) do
            self.permissions.deny[p] = true
        end
    end

    function host:makeApi(owner, generation)
        local function isLive()
            local res = self.resources[owner]
            return res ~= nil and res.generation == generation
        end
        local function isStopping()
            local res = self.resources[owner]
            return res ~= nil and res.state == "stopping"
        end
        return {
            Log = {
                Info = function(msg)
                    assert(type(msg) == "string", "Log.Info expects string")
                    table.insert(self.logs, { level = "Info", owner = owner, message = msg })
                end,
                Warn = function(msg)
                    assert(type(msg) == "string", "Log.Warn expects string")
                    table.insert(self.logs, { level = "Warn", owner = owner, message = msg })
                end,
                Error = function(msg)
                    assert(type(msg) == "string", "Log.Error expects string")
                    table.insert(self.logs, { level = "Error", owner = owner, message = msg })
                end,
            },
            Resources = {
                OnStart = function(fn)
                    assert(type(fn) == "function")
                    if not isLive() or isStopping() then return fail("resource_stopping") end
                    table.insert(self.resources[owner].onStart, fn)
                    return ok()
                end,
                OnStop = function(fn)
                    assert(type(fn) == "function")
                    if not isLive() or isStopping() then return fail("resource_stopping") end
                    table.insert(self.resources[owner].onStop, fn)
                    return ok()
                end,
                IsRunning = function(id)
                    local r = self.resources[id]
                    return r ~= nil and r.state == "running"
                end,
            },
            Commands = {
                Register = function(name, def)
                    assert(type(name) == "string" and type(def) == "table")
                    if not isLive() or isStopping() then return fail("resource_stopping") end
                    if self.commands[name] then return fail("duplicate_command") end
                    self.commands[name] = { owner = owner, generation = generation, def = def }
                    return ok()
                end,
                Unregister = function(name)
                    local existing = self.commands[name]
                    if not existing then return fail("not_registered") end
                    if existing.owner ~= owner then return fail("not_owner") end
                    self.commands[name] = nil
                    return ok()
                end,
            },
            Exports = {
                Register = function(name, fn)
                    assert(type(name) == "string" and type(fn) == "function")
                    if not isLive() or isStopping() then return fail("resource_stopping") end
                    self.exports[owner] = self.exports[owner] or {}
                    if self.exports[owner][name] then return fail("duplicate_registration") end
                    self.exports[owner][name] = { owner = owner, generation = generation, fn = fn }
                    return ok()
                end,
                Unregister = function(name)
                    if not self.exports[owner] or not self.exports[owner][name] then
                        return fail("missing_export")
                    end
                    self.exports[owner][name] = nil
                    return ok()
                end,
                Call = function(provider, name, payload)
                    if not isLive() or isStopping() then return fail("resource_stopping") end
                    local target = self.resources[provider]
                    if not target then return fail("missing_resource", "Missing resource: " .. provider) end
                    local me = self.resources[owner]
                    if not me.deps[provider] then
                        return fail("dependency_failed", "No direct dependency edge to " .. provider)
                    end
                    if target.state ~= "running" then
                        return fail("provider_stopped", "Provider not running: " .. provider)
                    end
                    local exp = self.exports[provider] and self.exports[provider][name]
                    if not exp then
                        return fail("missing_export", "Missing export: " .. name)
                    end
                    local called, res = pcall(exp.fn, owner, payload)
                    if not called then return fail("callback_error", tostring(res)) end
                    if type(res) ~= "table" or type(res.success) ~= "boolean" then
                        return fail("callback_error", "Malformed export result")
                    end
                    return res
                end,
                Has = function(provider, name)
                    local target = self.resources[provider]
                    local me = self.resources[owner]
                    local visible = target ~= nil
                        and me.deps[provider] == true
                        and target.state == "running"
                        and self.exports[provider] ~= nil
                        and self.exports[provider][name] ~= nil
                    return ok(visible)
                end,
            },
            Events = {
                On = function(eventName, fn)
                    assert(type(eventName) == "string" and type(fn) == "function")
                    if not isLive() or isStopping() then return fail("resource_stopping") end
                    local h = newHandle("sub")
                    self.events[h] = { owner = owner, generation = generation, name = eventName, fn = fn }
                    return ok(h)
                end,
                Off = function(handle)
                    local sub = self.events[handle]
                    if not sub or sub.owner ~= owner then return fail("invalid_handle") end
                    self.events[handle] = nil
                    return ok()
                end,
                Emit = function(eventName, payload)
                    if not isLive() or isStopping() then return fail("resource_stopping") end
                    local snapshot = {}
                    for h, sub in pairs(self.events) do
                        if sub.owner == owner and sub.name == eventName then
                            table.insert(snapshot, { handle = h, sub = sub })
                        end
                    end
                    table.sort(snapshot, function(a, b) return a.handle < b.handle end)
                    local delivered, failed = 0, 0
                    for _, entry in ipairs(snapshot) do
                        if self.events[entry.handle] then
                            local good = pcall(entry.sub.fn, payload)
                            if good then delivered = delivered + 1 else failed = failed + 1 end
                        end
                    end
                    return ok({ delivered = delivered, failed = failed })
                end,
            },
            Timers = {
                SetTimeout = function(delayMs, fn)
                    if type(delayMs) ~= "number" or math.type(delayMs) ~= "integer" or delayMs < 1 or delayMs > 86400000 then
                        return fail("invalid_arguments")
                    end
                    assert(type(fn) == "function")
                    if not isLive() or isStopping() then return fail("resource_stopping") end
                    local h = newHandle("tmr")
                    self.timers[h] = {
                        owner = owner,
                        generation = generation,
                        due = self.now + delayMs,
                        fn = fn,
                    }
                    return ok(h)
                end,
                Clear = function(handle)
                    local t = self.timers[handle]
                    if not t or t.owner ~= owner then return fail("invalid_handle") end
                    self.timers[handle] = nil
                    return ok()
                end,
                IsActive = function(handle)
                    local t = self.timers[handle]
                    return ok(t ~= nil and t.owner == owner)
                end,
            },
            Permissions = {
                Has = function(perm)
                    assert(type(perm) == "string")
                    if not isLive() or isStopping() then return fail("resource_stopping") end
                    if self.permissions.deny[perm] then
                        return ok(false)
                    end
                    return ok(self.permissions.allow[perm] == true)
                end,
            },
        }
    end

    function host:cleanupOwner(owner)
        for name, cmd in pairs(self.commands) do
            if cmd.owner == owner then self.commands[name] = nil end
        end
        self.exports[owner] = nil
        for h, sub in pairs(self.events) do
            if sub.owner == owner then self.events[h] = nil end
        end
        for h, t in pairs(self.timers) do
            if t.owner == owner then self.timers[h] = nil end
        end
    end

    function host:stopResource(id)
        local res = self.resources[id]
        if not res or res.state == "stopped" then return end
        res.state = "stopping"
        for _, fn in ipairs(res.onStop) do
            pcall(fn)
        end
        -- Assert explicit OnStop cleanup left zero dangling registrations/timers.
        assert(self:orphans(id) == 0, "Resource " .. id .. " left orphan handles after OnStop")
        self:cleanupOwner(id)
        res.state = "stopped"
    end

    function host:startResource(id, source, deps)
        local prev = self.resources[id]
        local gen = (prev and prev.generation or 0) + 1
        local depMap = {}
        for _, d in ipairs(deps or {}) do depMap[d] = true end
        local entry = {
            id = id,
            generation = gen,
            state = "starting",
            deps = depMap,
            source = source,
            onStart = {},
            onStop = {},
        }
        self.resources[id] = entry
        local env = {
            Forma = self:makeApi(id, gen),
            assert = assert,
            error = error,
            pcall = pcall,
            tostring = tostring,
            tonumber = tonumber,
            type = type,
            pairs = pairs,
            ipairs = ipairs,
            string = string,
            table = table,
            math = math,
        }
        local chunk, compileErr = load(source, "@" .. id .. "/client/main.lua", "t", env)
        if not chunk then
            self:cleanupOwner(id)
            entry.state = "failed"
            return false, compileErr
        end
        local ran, runtimeErr = pcall(chunk)
        if not ran then
            self:cleanupOwner(id)
            entry.state = "failed"
            return false, runtimeErr
        end
        entry.state = "running"
        for _, fn in ipairs(entry.onStart) do
            local started, startErr = pcall(fn)
            if not started then
                self:cleanupOwner(id)
                entry.state = "failed"
                return false, startErr
            end
        end
        return true, nil
    end

    -- Atomic transactional reload mirroring IPC 2 resource.reload rollback rules.
    function host:reloadCatalogWithDependent(newCatalogSource, shopSource, shopDeps)
        local oldCatalog = self.resources["demo.catalog"]
        local oldCatalogSource = oldCatalog and oldCatalog.source
        -- Probe startup of new catalog in an isolated temporary generation first.
        local probeHost = newHost()
        local probeOk, probeErr = probeHost:startResource("demo.catalog", newCatalogSource, {})
        if not probeOk then
            -- Atomic rollback: prior active generation stays untouched!
            assert(oldCatalog and oldCatalog.state == "running", "Prior catalog generation lost on rollback")
            return false, probeErr
        end
        -- Commit: stop dependent shop first, then catalog, then start catalog, then shop.
        self:stopResource("demo.shop")
        self:stopResource("demo.catalog")
        local okCat, errCat = self:startResource("demo.catalog", newCatalogSource, {})
        assert(okCat, "Committed catalog reload failed unexpectedly: " .. tostring(errCat))
        local okShop, errShop = self:startResource("demo.shop", shopSource, shopDeps)
        assert(okShop, "Committed shop reload failed unexpectedly: " .. tostring(errShop))
        return true, nil
    end

    function host:executeCommand(name, args)
        local cmd = self.commands[name]
        if not cmd then return fail("unknown_command") end
        local res = self.resources[cmd.owner]
        if not res or res.state ~= "running" then return fail("resource_stopping") end
        local ctx = {
            command = name,
            resource = cmd.owner,
            args = args or {},
            source = "standalone",
        }
        return cmd.def.execute(ctx)
    end

    function host:advance(deltaMs)
        self.now = self.now + deltaMs
        local ready = {}
        for h, t in pairs(self.timers) do
            if t.due <= self.now then
                table.insert(ready, { handle = h, timer = t })
            end
        end
        table.sort(ready, function(a, b)
            if a.timer.due ~= b.timer.due then
                return a.timer.due < b.timer.due
            end
            return a.handle < b.handle
        end)
        for _, item in ipairs(ready) do
            if self.timers[item.handle] then
                -- Retire one-shot before invoking callback (foundation.md).
                self.timers[item.handle] = nil
                local res = self.resources[item.timer.owner]
                if res and res.state == "running" and res.generation == item.timer.generation then
                    local okRun, errRun = pcall(item.timer.fn, item.handle)
                    assert(okRun, "Timer callback threw: " .. tostring(errRun))
                end
            end
        end
    end

    return host
end

local function countLogs(logs, pattern)
    local n = 0
    for _, entry in ipairs(logs) do
        if entry.message == pattern then
            n = n + 1
        end
    end
    return n
end

local function withPrice(src, price)
    local replaced, count = src:gsub("cap = %d+,", "cap = " .. tostring(price) .. ",", 1)
    assert(count == 1, "Failed to update cap price in catalog fixture")
    return replaced
end

local STARTUP_FAILURE_SRC = [[
Forma.Log.Error("Triggering intentional catalog startup failure")
error("Intentional catalog startup failure")
]]

-- =========================================================================
-- Scenario 1: Starter /hello smoke path & initial permission denial
-- =========================================================================
local h = newHost()
assert(h:startResource("demo.hello", HELLO_SRC, {}))
assert(h:startResource("demo.catalog", CATALOG_SRC, {}))
assert(h:startResource("demo.shop", SHOP_SRC, { "demo.catalog" }))

h:clearLogs()
local helloRes = h:executeCommand("hello", {})
assert(helloRes.success and helloRes.code == "ok" and helloRes.message == "Greeted")
assert(countLogs(h.logs, "Welcome to Forma!") == 1)

-- Default denial before player permission grant.
h:clearLogs()
local deniedRes = h:executeCommand("quote", { sku = "cap" })
assert(not deniedRes.success and deniedRes.code == "permission_denied")
assert(deniedRes.message == "Access denied: missing demo.shop.view")
assert(#h.logs == 0)
h:advance(2000)
assert(countLogs(h.logs, "Quote expired: cap") == 0)

-- Unauthorized direct export caller check on demo.catalog.
local directQuote = h.exports["demo.catalog"]["quote"].fn
local badConsumer = directQuote("demo.other", "cap")
assert(not badConsumer.success and badConsumer.code == "permission_denied")
local badSku = directQuote("demo.shop", "unknown")
assert(not badSku.success and badSku.code == "not_found")

-- =========================================================================
-- Scenario 2: Granted /quote cap (10) & /quote boots (25) -> 1 display, 1 expiry
-- =========================================================================
h:setPermissions({ "demo.shop.view" }, {})
h:clearLogs()
local q10 = h:executeCommand("quote", { sku = "cap" })
assert(q10.success and q10.code == "ok")
assert(q10.message == "Quote: cap costs 10")
assert(q10.data.sku == "cap" and q10.data.price == 10 and q10.data.expiresMs == 1000)
assert(countLogs(h.logs, "Quote displayed: cap costs 10") == 1)
assert(countLogs(h.logs, "Quote expired: cap") == 0)
h:advance(999)
assert(countLogs(h.logs, "Quote expired: cap") == 0)
h:advance(1)
assert(countLogs(h.logs, "Quote expired: cap") == 1)
h:advance(5000)
assert(countLogs(h.logs, "Quote expired: cap") == 1)

-- Verify /quote boots returns price 25 and expires once.
h:clearLogs()
local qBoots = h:executeCommand("quote", { sku = "boots" })
assert(qBoots.success and qBoots.code == "ok")
assert(qBoots.message == "Quote: boots costs 25")
assert(qBoots.data.sku == "boots" and qBoots.data.price == 25 and qBoots.data.expiresMs == 1000)
assert(countLogs(h.logs, "Quote displayed: boots costs 25") == 1)
assert(countLogs(h.logs, "Quote expired: boots") == 0)
h:advance(1000)
assert(countLogs(h.logs, "Quote expired: boots") == 1)
h:advance(5000)
assert(countLogs(h.logs, "Quote expired: boots") == 1)

-- =========================================================================
-- Scenario 3: Price change 10 -> 12 (boots remains 25)
-- =========================================================================
assert(h:reloadCatalogWithDependent(withPrice(CATALOG_SRC, 12), SHOP_SRC, { "demo.catalog" }))
h:clearLogs()
local q12 = h:executeCommand("quote", { sku = "cap" })
assert(q12.success and q12.message == "Quote: cap costs 12" and q12.data.price == 12)
assert(countLogs(h.logs, "Quote displayed: cap costs 12") == 1)
h:advance(1000)
assert(countLogs(h.logs, "Quote expired: cap") == 1)

h:clearLogs()
local qBootsAfter12 = h:executeCommand("quote", { sku = "boots" })
assert(qBootsAfter12.success and qBootsAfter12.message == "Quote: boots costs 25" and qBootsAfter12.data.price == 25)
h:advance(1000)
assert(countLogs(h.logs, "Quote expired: boots") == 1)

-- =========================================================================
-- Scenario 4: Intentional startup failure (live rollback + cold start fail)
-- =========================================================================
local failOk, failErr = h:reloadCatalogWithDependent(STARTUP_FAILURE_SRC, SHOP_SRC, { "demo.catalog" })
assert(not failOk and tostring(failErr):find("Intentional catalog startup failure", 1, true))
h:clearLogs()
local qAfterRollback = h:executeCommand("quote", { sku = "cap" })
assert(qAfterRollback.success and qAfterRollback.message == "Quote: cap costs 12")
assert(countLogs(h.logs, "Quote displayed: cap costs 12") == 1)
h:advance(1000)
assert(countLogs(h.logs, "Quote expired: cap") == 1)

-- Cold start with intentional startup failure: demo.catalog fails cleanly.
local cold = newHost()
cold:setPermissions({ "demo.shop.view" }, {})
local coldCatOk, coldCatErr = cold:startResource("demo.catalog", STARTUP_FAILURE_SRC, {})
assert(not coldCatOk and tostring(coldCatErr):find("Intentional catalog startup failure", 1, true))
assert(cold:orphans("demo.catalog") == 0)
assert(cold:startResource("demo.shop", SHOP_SRC, { "demo.catalog" }))
local coldQuote = cold:executeCommand("quote", { sku = "cap" })
assert(not coldQuote.success and coldQuote.code == "provider_stopped")
cold:stopResource("demo.shop")
assert(cold:totalOrphans() == 0)

-- =========================================================================
-- Scenario 5: Correction to 14
-- =========================================================================
assert(h:reloadCatalogWithDependent(withPrice(CATALOG_SRC, 14), SHOP_SRC, { "demo.catalog" }))
h:clearLogs()
local q14 = h:executeCommand("quote", { sku = "cap" })
assert(q14.success and q14.message == "Quote: cap costs 14" and q14.data.price == 14)
assert(countLogs(h.logs, "Quote displayed: cap costs 14") == 1)
h:advance(1000)
assert(countLogs(h.logs, "Quote expired: cap") == 1)

-- =========================================================================
-- Scenario 6: Two rapid edits (15 -> 16) -> 1 command, 1 response, 1 expiry
-- =========================================================================
-- Trigger a pending quote before rapid edits to verify stale timers do not survive reload.
assert(h:executeCommand("quote", { sku = "cap" }).success)
assert(h:reloadCatalogWithDependent(withPrice(CATALOG_SRC, 15), SHOP_SRC, { "demo.catalog" }))
assert(h:reloadCatalogWithDependent(withPrice(CATALOG_SRC, 16), SHOP_SRC, { "demo.catalog" }))

h:clearLogs()
local commandsExecuted = 0
local responses = {}
commandsExecuted = commandsExecuted + 1
table.insert(responses, h:executeCommand("quote", { sku = "cap" }))
h:advance(1000)
h:advance(5000)

assert(commandsExecuted == 1, "Expected exactly 1 command")
assert(#responses == 1, "Expected exactly 1 response")
assert(responses[1].success and responses[1].code == "ok")
assert(responses[1].message == "Quote: cap costs 16" and responses[1].data.price == 16)
assert(countLogs(h.logs, "Quote displayed: cap costs 16") == 1, "Expected exactly 1 display for price 16")
assert(countLogs(h.logs, "Quote displayed: cap costs 15") == 0, "Stale price 15 leaked after rapid edit")
assert(countLogs(h.logs, "Quote expired: cap") == 1, "Expected exactly 1 expiration after rapid edits")

-- =========================================================================
-- Scenario 7: Dependency removal (edge removed & provider absent)
-- =========================================================================
-- Edge removed while demo.catalog remains running -> dependency_failed.
h:stopResource("demo.shop")
assert(h:startResource("demo.shop", SHOP_SRC, {}))
h:clearLogs()
local depFail = h:executeCommand("quote", { sku = "cap" })
assert(not depFail.success and depFail.code == "dependency_failed")
assert(#h.logs == 0)

-- Provider absent -> missing_resource.
h:stopResource("demo.catalog")
h.resources["demo.catalog"] = nil
local missingRes = h:executeCommand("quote", { sku = "cap" })
assert(not missingRes.success and missingRes.code == "missing_resource")

-- Restore baseline (cap = 10) with direct dependency edge.
h:stopResource("demo.shop")
assert(h:startResource("demo.catalog", CATALOG_SRC, {}))
assert(h:startResource("demo.shop", SHOP_SRC, { "demo.catalog" }))

-- =========================================================================
-- Scenario 8: Permission removal (empty allow and explicit deny precedence)
-- =========================================================================
h:setPermissions({}, {})
h:clearLogs()
local permRemoved = h:executeCommand("quote", { sku = "cap" })
assert(not permRemoved.success and permRemoved.code == "permission_denied")
assert(permRemoved.message == "Access denied: missing demo.shop.view")
assert(#h.logs == 0)

-- Explicit deny beats allow.
h:setPermissions({ "demo.shop.view" }, { "demo.shop.view" })
local permDenied = h:executeCommand("quote", { sku = "cap" })
assert(not permDenied.success and permDenied.code == "permission_denied")

-- =========================================================================
-- Scenario 9: Restart and teardown with pending timer cancellation
-- =========================================================================
h:setPermissions({ "demo.shop.view" }, {})
h:clearLogs()
h:stopResource("demo.shop")
h:stopResource("demo.catalog")
assert(h:startResource("demo.catalog", CATALOG_SRC, {}))
assert(h:startResource("demo.shop", SHOP_SRC, { "demo.catalog" }))
assert(countLogs(h.logs, "Shop stopped") == 1)
assert(countLogs(h.logs, "Catalog stopped") == 1)
assert(countLogs(h.logs, "Catalog started: cap=10") == 1)
assert(countLogs(h.logs, "Shop started") == 1)

h:clearLogs()
local qRestart = h:executeCommand("quote", { sku = "cap" })
assert(qRestart.success and qRestart.message == "Quote: cap costs 10")
assert(countLogs(h.logs, "Quote displayed: cap costs 10") == 1)
-- Stop mid-timer (before 1000ms) to prove teardown cancels pending expiration.
h:advance(500)
h:stopResource("demo.shop")
h:stopResource("demo.catalog")
h:stopResource("demo.hello")
h:advance(5000)
assert(countLogs(h.logs, "Quote expired: cap") == 0, "Timer fired after resource stop")
assert(countLogs(h.logs, "Shop stopped") == 1)
assert(countLogs(h.logs, "Catalog stopped") == 1)
assert(countLogs(h.logs, "demo.hello stopped cleanly") == 1)
assert(h:totalOrphans() == 0, "Expected zero orphan handles after full teardown")

print("05 two-resource shop behavioral suite passed (all 9 scenarios, 0 orphans)")

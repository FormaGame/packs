-- Multi-VM Lua 5.4 simulation test for fixtures/voting (demo.voting).
-- Exercises the real shared/config.lua, server/marker.lua, server/main.lua, and client/main.lua
-- across an isolated authoritative server VM and isolated client VMs (Player A, Player B, Player C, Operator).
-- IMPORTANT: A simulated Lua test validates script logic and contract alignment only.
-- It does NOT replace real Unreal Engine dedicated-server multiplayer execution.

local function fileExists(path)
    local f = io.open(path, "rb")
    if f then f:close() return true end
    return false
end

local function readAll(path)
    local f = assert(io.open(path, "rb"), "Could not open " .. path)
    local data = f:read("*a")
    f:close()
    return data
end

local BASE = fileExists("fixtures/voting/experience/packages/voting/shared/config.lua")
    and "fixtures/voting/experience/packages/voting/"
    or (fileExists("voting/experience/packages/voting/shared/config.lua")
        and "voting/experience/packages/voting/"
        or "profile/experience/packages/voting/")

local SHARED_SRC = readAll(BASE .. "shared/config.lua")
local MARKER_SRC = readAll(BASE .. "server/marker.lua")
local SERVER_SRC = readAll(BASE .. "server/main.lua")
local CLIENT_SRC = readAll(BASE .. "client/main.lua")

local function deepCopy(v)
    if type(v) ~= "table" then return v end
    local out = {}
    for k, val in pairs(v) do
        out[k] = deepCopy(val)
    end
    return out
end

local function ok(data, message)
    return { success = true, code = "ok", message = message or "", data = data }
end

local function fail(code, message)
    return { success = false, code = code, message = message or code }
end

local function addrKey(addr)
    return tostring(addr.scope) .. ":" .. tostring(addr.subject or "") .. ":" .. tostring(addr.key)
end

local function validateRouteFields(schema, payload)
    if type(payload) ~= "table" then return false end
    for k, _ in pairs(payload) do
        if k == "sender" or k == "requestId" or schema.fields[k] == nil then
            return false
        end
    end
    for field, kind in pairs(schema.fields) do
        local v = payload[field]
        if kind == "string" then
            if type(v) ~= "string" then return false end
        elseif kind == "integer" then
            if type(v) ~= "number" or math.type(v) ~= "integer" then return false end
        elseif kind == "number" then
            if type(v) ~= "number" then return false end
        elseif kind == "boolean" then
            if type(v) ~= "boolean" then return false end
        else
            return false
        end
    end
    return true
end

local function countKeys(tbl)
    local n = 0
    for _ in pairs(tbl) do
        n = n + 1
    end
    return n
end

local function newCluster()
    local cluster = {
        nextHandle = 0,
        nextReqId = 0,
        revision = 0,
        stateStore = {},
        serverRoutes = {},
        serverConnHandlers = {},
        serverStart = {},
        serverStop = {},
        serverSubs = {},
        serverLogs = {},
        serverRunning = false,
        clients = {},
        access = {
            everyone = { ["voting.vote"] = true },
            players = {},
        },
        configPublic = {
            ["voting.question"] = "What should the next activity be?",
            ["voting.option1"] = "Street racing",
            ["voting.option2"] = "Exploration",
            ["voting.option3"] = "Free roam",
        },
        configServer = {
            ["voting.audit_tag"] = "demo-voting-server-only-config",
        },
        pendingNetworkQueue = {},
        deferDelivery = false,
        batchSetCalls = 0,
        compareAndSetCalls = 0,
        nextBatchSetError = nil,
        beforeBatchSetHook = nil,
    }

    local function newHandle(prefix)
        cluster.nextHandle = cluster.nextHandle + 1
        return prefix .. ":" .. tostring(cluster.nextHandle)
    end

    function cluster:hasPermission(perm, playerId)
        local p = self.access.players[playerId]
        if p and p.deny and p.deny[perm] then return false end
        if self.access.everyoneDeny and self.access.everyoneDeny[perm] then return false end
        if p and p.allow and p.allow[perm] then return true end
        return self.access.everyone[perm] == true
    end

    function cluster:grantPlayer(playerId, perm)
        self.access.players[playerId] = self.access.players[playerId] or { allow = {}, deny = {} }
        self.access.players[playerId].allow[perm] = true
    end

    function cluster:denyPlayer(playerId, perm)
        self.access.players[playerId] = self.access.players[playerId] or { allow = {}, deny = {} }
        self.access.players[playerId].deny[perm] = true
    end

    function cluster:replicatePublicState(key, value)
        for _, c in pairs(self.clients) do
            if c.connected and c.running then
                for _, sub in pairs(c.stateSubs) do
                    if sub.addr.scope == "global" and sub.addr.key == key then
                        sub.fn(key, deepCopy(value))
                    end
                end
            end
        end
    end

    function cluster:startServer()
        self.stateStore = {}
        self.serverRoutes = {}
        self.serverConnHandlers = {}
        self.serverStart = {}
        self.serverStop = {}
        self.serverSubs = {}
        self.serverRunning = false

        local serverApi = {
            Runtime = {
                GetInfo = function() return ok({ mode = "dedicated", role = "server", version = "1.0.0" }) end,
            },
            Session = {
                Get = function() return ok({ id = "sess-voting-01", mode = "dedicated", active = true }) end,
            },
            Config = {
                Get = function(key, fallback)
                    if self.configServer[key] ~= nil then return ok(deepCopy(self.configServer[key])) end
                    if self.configPublic[key] ~= nil then return ok(deepCopy(self.configPublic[key])) end
                    if fallback ~= nil then return ok(deepCopy(fallback)) end
                    return fail("missing_key")
                end,
            },
            Log = {
                Info = function(m) table.insert(self.serverLogs, { level = "Info", message = m }) end,
                Warn = function(m) table.insert(self.serverLogs, { level = "Warn", message = m }) end,
                Error = function(m) table.insert(self.serverLogs, { level = "Error", message = m }) end,
            },
            Permissions = {
                Has = function(perm, playerId)
                    return ok(self:hasPermission(perm, playerId))
                end,
            },
            State = {
                SetScoped = function(addr, value)
                    self.revision = self.revision + 1
                    local k = addrKey(addr)
                    self.stateStore[k] = { scope = addr.scope, key = addr.key, value = deepCopy(value), revision = self.revision }
                    if addr.scope == "global" then
                        self:replicatePublicState(addr.key, value)
                    end
                    return ok({ revision = self.revision })
                end,
                GetScoped = function(addr)
                    local rec = self.stateStore[addrKey(addr)]
                    if not rec then return fail("not_found") end
                    return ok({ value = deepCopy(rec.value), revision = rec.revision })
                end,
                CompareAndSet = function(addr, expectedRev, value)
                    self.compareAndSetCalls = self.compareAndSetCalls + 1
                    local k = addrKey(addr)
                    local rec = self.stateStore[k]
                    local curRev = rec and rec.revision or 0
                    if curRev ~= expectedRev then return fail("conflict") end
                    self.revision = self.revision + 1
                    self.stateStore[k] = { scope = addr.scope, key = addr.key, value = deepCopy(value), revision = self.revision }
                    if addr.scope == "global" then
                        self:replicatePublicState(addr.key, value)
                    end
                    return ok({ revision = self.revision })
                end,
                BatchSet = function(entries)
                    self.batchSetCalls = self.batchSetCalls + 1
                    if self.beforeBatchSetHook ~= nil then
                        local hook = self.beforeBatchSetHook
                        self.beforeBatchSetHook = nil
                        hook(self, entries)
                    end
                    if self.nextBatchSetError ~= nil then
                        local err = self.nextBatchSetError
                        self.nextBatchSetError = nil
                        return deepCopy(err)
                    end
                    if type(entries) ~= "table" or #entries < 1 or #entries > 64 then
                        return fail("invalid_arguments", "BatchSet requires 1..64 entries")
                    end
                    -- Phase 1: Validate every entry, address uniqueness, and pre-commit live revision
                    -- before mutating ANY key (strict atomic all-or-nothing semantics).
                    local seen = {}
                    for i = 1, #entries do
                        local entry = entries[i]
                        if type(entry) ~= "table"
                            or type(entry.address) ~= "table"
                            or type(entry.address.scope) ~= "string"
                            or type(entry.address.key) ~= "string"
                            or type(entry.revision) ~= "number"
                            or math.type(entry.revision) ~= "integer"
                            or entry.revision < 0
                            or entry.value == nil
                        then
                            return fail("invalid_arguments", "Malformed BatchSet entry at index " .. tostring(i))
                        end
                        local k = addrKey(entry.address)
                        if seen[k] then
                            return fail("invalid_arguments", "Duplicate address in BatchSet: " .. k)
                        end
                        seen[k] = true
                        local rec = self.stateStore[k]
                        local curRev = rec and rec.revision or 0
                        if curRev ~= entry.revision then
                            return fail("conflict", "Revision mismatch for " .. k)
                        end
                    end
                    -- Phase 2: Commit all entries with strictly increasing revisions in input order,
                    -- then replicate global entries in one atomic publication.
                    local replications = {}
                    for i = 1, #entries do
                        local entry = entries[i]
                        local k = addrKey(entry.address)
                        self.revision = self.revision + 1
                        self.stateStore[k] = {
                            scope = entry.address.scope,
                            key = entry.address.key,
                            value = deepCopy(entry.value),
                            revision = self.revision,
                        }
                        if entry.address.scope == "global" then
                            replications[#replications + 1] = { key = entry.address.key, value = entry.value }
                        end
                    end
                    for _, rep in ipairs(replications) do
                        self:replicatePublicState(rep.key, rep.value)
                    end
                    return ok(self.revision)
                end,
            },
            Network = {
                On = function(topic, schema, fn)
                    if self.serverRoutes[topic] then return fail("duplicate_registration") end
                    local h = newHandle("srv-net")
                    self.serverRoutes[topic] = { handle = h, schema = deepCopy(schema), fn = fn }
                    self.serverSubs[h] = { kind = "network", topic = topic }
                    return ok(h)
                end,
            },
            Server = {
                OnConnection = function(fn)
                    local h = newHandle("srv-conn")
                    self.serverConnHandlers[h] = fn
                    self.serverSubs[h] = { kind = "connection" }
                    return ok(h)
                end,
            },
            Subscriptions = {
                Unsubscribe = function(handle)
                    local info = self.serverSubs[handle]
                    if not info then return fail("invalid_handle") end
                    self.serverSubs[handle] = nil
                    if info.kind == "network" then
                        self.serverRoutes[info.topic] = nil
                    elseif info.kind == "connection" then
                        self.serverConnHandlers[handle] = nil
                    end
                    return ok()
                end,
            },
            Resources = {
                OnStart = function(fn) table.insert(self.serverStart, fn) return ok() end,
                OnStop = function(fn) table.insert(self.serverStop, fn) return ok() end,
            },
        }

        local env = {
            Forma = serverApi,
            assert = assert, error = error, pcall = pcall,
            tostring = tostring, tonumber = tonumber, type = type,
            pairs = pairs, ipairs = ipairs, string = string, table = table, math = math,
        }
        assert(load(SHARED_SRC, "@shared/config.lua", "t", env))()
        assert(load(MARKER_SRC, "@server/marker.lua", "t", env))()
        assert(load(SERVER_SRC, "@server/main.lua", "t", env))()
        self.serverRunning = true
        for _, fn in ipairs(self.serverStart) do fn() end
    end

    function cluster:stopServer()
        if not self.serverRunning then return end
        self.serverRunning = false
        for i = #self.serverStop, 1, -1 do self.serverStop[i]() end
        local leftover = 0
        for _ in pairs(self.serverSubs) do leftover = leftover + 1 end
        assert(leftover == 0, "Server left orphan subscriptions after OnStop: " .. tostring(leftover))
        local routesLeft = 0
        for _ in pairs(self.serverRoutes) do routesLeft = routesLeft + 1 end
        assert(routesLeft == 0, "Server left orphan network routes after OnStop")
    end

    function cluster:dispatchServerRoute(sender, topic, payload)
        if not self.serverRunning then return fail("unavailable", "Server resource stopped") end
        local route = self.serverRoutes[topic]
        if not route then return fail("permission_denied", "Undeclared route") end
        if not validateRouteFields(route.schema, payload) then
            return fail("invalid_payload", "Schema mismatch")
        end
        self.nextReqId = self.nextReqId + 1
        local ctx = { sender = sender, requestId = "req-" .. tostring(self.nextReqId) }
        return route.fn(ctx, deepCopy(payload))
    end

    function cluster:connectClient(playerId)
        local c = {
            playerId = playerId,
            connected = true,
            running = false,
            commands = {},
            stateSubs = {},
            sessionSubs = {},
            nativeSubs = {},
            subs = {},
            tasks = {},
            cancelledTasks = 0,
            logs = {},
            onStart = {},
            onStop = {},
            nextTransportReject = nil,
            lastRequestCallback = nil,
        }
        self.clients[playerId] = c

        local clientApi = {
            Session = {
                Get = function()
                    return ok({ id = "sess-voting-01", mode = "remote", active = c.connected })
                end,
                OnChange = function(fn)
                    local h = newHandle("cli-sess")
                    c.sessionSubs[h] = fn
                    c.subs[h] = { kind = "session" }
                    return ok(h)
                end,
            },
            Log = {
                Info = function(m) table.insert(c.logs, { level = "Info", message = m }) end,
                Warn = function(m) table.insert(c.logs, { level = "Warn", message = m }) end,
                Error = function(m) table.insert(c.logs, { level = "Error", message = m }) end,
            },
            State = {
                GetScoped = function(addr)
                    if addr.scope == "server" then
                        return fail("permission_denied", "Server-only state is not visible to clients")
                    end
                    if not c.connected then return fail("unavailable") end
                    local rec = self.stateStore[addrKey(addr)]
                    if not rec then return fail("not_found") end
                    return ok({ value = deepCopy(rec.value), revision = rec.revision })
                end,
                SubscribeScoped = function(addr, fn)
                    if addr.scope == "server" then
                        return fail("permission_denied", "Server-only state cannot be subscribed by clients")
                    end
                    local h = newHandle("cli-state")
                    c.stateSubs[h] = { addr = deepCopy(addr), fn = fn }
                    c.subs[h] = { kind = "state" }
                    return ok(h)
                end,
            },
            Network = {
                Request = function(topic, payload, done)
                    c.lastRequestCallback = done
                    if c.nextTransportReject ~= nil then
                        local rej = c.nextTransportReject
                        c.nextTransportReject = nil
                        return deepCopy(rej)
                    end
                    if not c.connected then return fail("disconnected", "Not connected") end
                    local th = newHandle("task")
                    local task = { handle = th, cancelled = false, completed = false, done = done, topic = topic, payload = deepCopy(payload) }
                    c.tasks[th] = task
                    local function deliver()
                        if task.cancelled or task.completed then return end
                        task.completed = true
                        c.tasks[th] = nil
                        local res = self:dispatchServerRoute(c.playerId, topic, payload)
                        done(deepCopy(res))
                    end
                    if self.deferDelivery then
                        table.insert(self.pendingNetworkQueue, { task = task, deliver = deliver, client = c })
                    else
                        deliver()
                    end
                    return ok(th)
                end,
            },
            Tasks = {
                Cancel = function(handle)
                    local t = c.tasks[handle]
                    if not t then return fail("invalid_handle") end
                    t.cancelled = true
                    c.tasks[handle] = nil
                    c.cancelledTasks = c.cancelledTasks + 1
                    return ok()
                end,
            },
            NativeEvents = {
                Subscribe = function(ev, _, fn)
                    local h = newHandle("cli-nat")
                    c.nativeSubs[h] = { event = ev, fn = fn }
                    c.subs[h] = { kind = "native" }
                    return ok(h)
                end,
            },
            Subscriptions = {
                Unsubscribe = function(handle)
                    local info = c.subs[handle]
                    if not info then return fail("invalid_handle") end
                    c.subs[handle] = nil
                    if info.kind == "state" then c.stateSubs[handle] = nil
                    elseif info.kind == "session" then c.sessionSubs[handle] = nil
                    elseif info.kind == "native" then c.nativeSubs[handle] = nil
                    end
                    return ok()
                end,
            },
            Commands = {
                Register = function(name, def)
                    if c.commands[name] then return fail("duplicate_command") end
                    c.commands[name] = def
                    return ok()
                end,
                Unregister = function(name)
                    if not c.commands[name] then return fail("not_registered") end
                    c.commands[name] = nil
                    return ok()
                end,
            },
            Resources = {
                OnStart = function(fn) table.insert(c.onStart, fn) return ok() end,
                OnStop = function(fn) table.insert(c.onStop, fn) return ok() end,
            },
        }

        local env = {
            Forma = clientApi,
            assert = assert, error = error, pcall = pcall,
            tostring = tostring, tonumber = tonumber, type = type,
            pairs = pairs, ipairs = ipairs, string = string, table = table, math = math,
        }
        assert(load(SHARED_SRC, "@shared/config.lua", "t", env))()
        -- Verify server marker is NEVER loaded on clients!
        assert(env.VotingServerMarker == nil, "Server marker must never exist on client VM")
        assert(load(CLIENT_SRC, "@client/main.lua", "t", env))()
        c.env = env
        c.running = true
        for _, fn in ipairs(c.onStart) do fn() end
        -- Notify server OnConnection(playerId, true)
        for _, fn in pairs(self.serverConnHandlers) do fn(playerId, true) end
        -- Deliver initial replicated baseline to newly subscribed client
        local pub = self.stateStore["global::voting.public"]
        if pub then
            for _, sub in pairs(c.stateSubs) do
                if sub.addr.scope == "global" and sub.addr.key == "voting.public" then
                    sub.fn("voting.public", deepCopy(pub.value))
                end
            end
        end
        return c
    end

    function cluster:disconnectClient(playerId)
        local c = self.clients[playerId]
        assert(c and c.connected)
        c.connected = false
        -- Fail any pending requests for this client with disconnected.
        for _, item in ipairs(self.pendingNetworkQueue) do
            if item.client == c and not item.task.completed and not item.task.cancelled then
                item.task.completed = true
                c.tasks[item.task.handle] = nil
                item.task.done(fail("disconnected", "Disconnected"))
            end
        end
        for _, sub in pairs(c.nativeSubs) do
            if sub.event == "network.disconnected" then
                sub.fn({ reason = "client_left" })
            end
        end
        for _, fn in pairs(c.sessionSubs) do
            fn({ id = "sess-voting-01", mode = "remote", active = false })
        end
        for _, fn in pairs(self.serverConnHandlers) do fn(playerId, false) end
        -- Stop client resource cleanly on leaving session
        c.running = false
        for i = #c.onStop, 1, -1 do c.onStop[i]() end
        local subCount = countKeys(c.subs)
        assert(subCount == 0, "Client left orphan subscriptions after OnStop")
        local cmdCount = countKeys(c.commands)
        assert(cmdCount == 0, "Client left orphan commands after OnStop")
        local taskCount = countKeys(c.tasks)
        assert(taskCount == 0, "Client left orphan tasks after OnStop: " .. tostring(taskCount))
    end

    function cluster:stopClientOnly(playerId)
        local c = self.clients[playerId]
        assert(c and c.running)
        c.running = false
        for i = #c.onStop, 1, -1 do c.onStop[i]() end
        assert(countKeys(c.subs) == 0, "Client left orphan subscriptions after OnStop")
        assert(countKeys(c.commands) == 0, "Client left orphan commands after OnStop")
        assert(countKeys(c.tasks) == 0, "Client left orphan tasks after OnStop")
    end

    function cluster:failPendingClientRequest(playerId, code, message)
        local c = self.clients[playerId]
        assert(c)
        local remaining = {}
        local fired = 0
        for _, item in ipairs(self.pendingNetworkQueue) do
            if item.client == c and not item.task.completed and not item.task.cancelled then
                item.task.completed = true
                c.tasks[item.task.handle] = nil
                fired = fired + 1
                item.task.done(fail(code, message))
            else
                table.insert(remaining, item)
            end
        end
        self.pendingNetworkQueue = remaining
        return fired
    end

    function cluster:simulateSessionDrop(playerId, reason)
        local c = self.clients[playerId]
        assert(c)
        c.connected = false
        for _, sub in pairs(c.nativeSubs) do
            if sub.event == "network.disconnected" then
                sub.fn({ reason = reason or "transport_drop" })
            end
        end
        for _, fn in pairs(c.sessionSubs) do
            fn({ id = "sess-voting-01", mode = "remote", active = false })
        end
    end

    function cluster:simulateSessionRestore(playerId)
        local c = self.clients[playerId]
        assert(c and c.running)
        c.connected = true
        for _, fn in pairs(c.sessionSubs) do
            fn({ id = "sess-voting-01", mode = "remote", active = true })
        end
        local pub = self.stateStore["global::voting.public"]
        if pub then
            for _, sub in pairs(c.stateSubs) do
                if sub.addr.scope == "global" and sub.addr.key == "voting.public" then
                    sub.fn("voting.public", deepCopy(pub.value))
                end
            end
        end
    end

    function cluster:runCommand(playerId, action)
        local c = self.clients[playerId]
        assert(c and c.commands["vote"], "vote command not registered for " .. playerId)
        return c.commands["vote"].execute({ command = "vote", resource = "demo.voting", args = { action = action }, source = "client" })
    end

    function cluster:flushNetwork()
        local q = self.pendingNetworkQueue
        self.pendingNetworkQueue = {}
        for _, item in ipairs(q) do
            item.deliver()
        end
    end

    return cluster
end

local function hasLog(logs, substr)
    for _, entry in ipairs(logs) do
        if entry.message:find(substr, 1, true) then
            return true
        end
    end
    return false
end

-- =========================================================================
-- REQUIRED 11-STEP DETERMINISTIC MULTIPLAYER SCENARIO (Section 11)
-- =========================================================================
local PLAYER_A = "11111111-1111-4111-8111-111111111111"
local PLAYER_B = "22222222-2222-4222-8222-222222222222"
local PLAYER_C = "33333333-3333-4333-8333-333333333333"
local OPERATOR = "99999999-9999-4999-8999-999999999999"

local net = newCluster()
net:grantPlayer(OPERATOR, "voting.admin")
net:startServer()

-- Step 1: Player A connects.
local cA = net:connectClient(PLAYER_A)
local resA0 = net:runCommand(PLAYER_A, "results")
assert(resA0.success and resA0.message:find("Round 1 (open)", 1, true) and resA0.data.total == 0)

-- Step 2: Player B connects.
local cB = net:connectClient(PLAYER_B)
local resB0 = net:runCommand(PLAYER_B, "results")
assert(resB0.success and resB0.data.round == 1 and resB0.data.total == 0)

-- Verify client CANNOT read server-private state!
local privProbe = cA.env.Forma.State.GetScoped({ scope = "server", key = "voting.private" })
assert(not privProbe.success and privProbe.code == "permission_denied")

-- Step 3: Player A votes for option 1.
cA.logs = {}
assert(net:runCommand(PLAYER_A, "1").success)
assert(hasLog(cA.logs, "Vote accepted for option 1 (Round 1 total: 1 | 1:1, 2:0, 3:0)"))

-- Step 4: Player B votes for option 2.
cB.logs = {}
assert(net:runCommand(PLAYER_B, "2").success)
assert(hasLog(cB.logs, "Vote accepted for option 2 (Round 1 total: 2 | 1:1, 2:1, 3:0)"))

-- Step 5: Both see matching results.
local resA5 = net:runCommand(PLAYER_A, "results")
local resB5 = net:runCommand(PLAYER_B, "results")
assert(resA5.success and resB5.success)
assert(resA5.message:find("1) Street racing: 1, 2) Exploration: 1, 3) Free roam: 0 | Total: 2", 1, true))
assert(resB5.message:find("1) Street racing: 1, 2) Exploration: 1, 3) Free roam: 0 | Total: 2", 1, true))

-- Step 6: Player A attempts another vote and is refused.
cA.logs = {}
assert(net:runCommand(PLAYER_A, "3").success) -- request enqueued
assert(hasLog(cA.logs, "Vote action rejected (conflict): You have already voted in round 1"))
assert(net:runCommand(PLAYER_A, "results").data.total == 2)

-- Step 7: Player B disconnects.
net:disconnectClient(PLAYER_B)

-- Step 8: Player B reconnects.
cB = net:connectClient(PLAYER_B)

-- Step 9: Both see consistent current results, and Player B still cannot double-vote.
local resA9 = net:runCommand(PLAYER_A, "results")
local resB9 = net:runCommand(PLAYER_B, "results")
assert(resA9.message:find("1) Street racing: 1, 2) Exploration: 1, 3) Free roam: 0 | Total: 2", 1, true))
assert(resB9.message:find("1) Street racing: 1, 2) Exploration: 1, 3) Free roam: 0 | Total: 2", 1, true))
cB.logs = {}
assert(net:runCommand(PLAYER_B, "3").success)
assert(hasLog(cB.logs, "Vote action rejected (conflict): You have already voted in round 1"))

-- Verify ordinary player CANNOT reset or close.
cA.logs = {}
assert(net:runCommand(PLAYER_A, "reset").success)
assert(hasLog(cA.logs, "Vote action denied: Missing permission: voting.admin"))

-- Step 10: An authorized operator resets the round.
local cOp = net:connectClient(OPERATOR)
cOp.logs = {}
assert(net:runCommand(OPERATOR, "reset").success)
assert(hasLog(cOp.logs, "Round reset accepted: now on round 2 (open)"))

-- Step 11: Both Player A and Player B see the new round.
local resA11 = net:runCommand(PLAYER_A, "results")
local resB11 = net:runCommand(PLAYER_B, "results")
assert(resA11.message:find("Round 2 (open) | What should the next activity be? | 1) Street racing: 0, 2) Exploration: 0, 3) Free roam: 0 | Total: 0", 1, true))
assert(resB11.message:find("Round 2 (open) | What should the next activity be? | 1) Street racing: 0, 2) Exploration: 0, 3) Free roam: 0 | Total: 0", 1, true))

-- =========================================================================
-- ADDITIONAL EDGE CASES: simultaneous votes, late join, invalid inputs,
-- round close + vote after completion, missing permission, timeout/disconnect,
-- and full server restart cleanup.
-- =========================================================================

-- Simultaneous votes in Round 2 (deferred delivery queue).
net.deferDelivery = true
cA.logs = {}
cB.logs = {}
assert(net:runCommand(PLAYER_A, "1").success)
assert(net:runCommand(PLAYER_B, "1").success)
net:flushNetwork()
net.deferDelivery = false
assert(hasLog(cA.logs, "Vote accepted for option 1"))
assert(hasLog(cB.logs, "Vote accepted for option 1"))
assert(net:runCommand(PLAYER_A, "results").message:find("1) Street racing: 2, 2) Exploration: 0, 3) Free roam: 0 | Total: 2", 1, true))

-- Late joining player C sees current Round 2 totals immediately.
local cC = net:connectClient(PLAYER_C)
assert(net:runCommand(PLAYER_C, "results").message:find("1) Street racing: 2, 2) Exploration: 0, 3) Free roam: 0 | Total: 2", 1, true))

-- Invalid option via command (/vote 4 -> server rejects invalid_arguments; /vote banana -> client usage error).
cC.logs = {}
assert(net:runCommand(PLAYER_C, "4").success)
assert(hasLog(cC.logs, "Vote action rejected (invalid_arguments): Invalid option 4"))
local badCmd = net:runCommand(PLAYER_C, "banana")
assert(not badCmd.success and badCmd.code == "invalid_arguments")

-- Incorrect round identifier, malformed payload, forged sender, missing identity, missing permission.
assert(net:dispatchServerRoute(PLAYER_C, "vote.cast", { round = 99, option = 1 }).code == "conflict")
assert(net:dispatchServerRoute(PLAYER_C, "vote.cast", { round = "two", option = 1 }).code == "invalid_payload")
assert(net:dispatchServerRoute(PLAYER_C, "vote.cast", { round = 2, option = 1, sender = OPERATOR }).code == "invalid_payload")
assert(net:dispatchServerRoute("", "vote.cast", { round = 2, option = 1 }).code == "permission_denied")
net:denyPlayer(PLAYER_C, "voting.vote")
assert(net:dispatchServerRoute(PLAYER_C, "vote.cast", { round = 2, option = 3 }).code == "permission_denied")

-- Round completion (/vote close) and rejection of votes after completion.
cOp.logs = {}
assert(net:runCommand(OPERATOR, "close").success)
assert(hasLog(cOp.logs, "Round 2 closed: Street racing (2 votes)"))
assert(net:runCommand(PLAYER_A, "results").message:find("Result: Street racing", 1, true))
net.access.players[PLAYER_C].deny = {}
assert(net:dispatchServerRoute(PLAYER_C, "vote.cast", { round = 2, option = 3 }).code == "conflict")

-- Disconnect while request is in flight -> client handles disconnected cleanly.
net.deferDelivery = true
cC.logs = {}
assert(net:runCommand(PLAYER_C, "3").success)
net:disconnectClient(PLAYER_C)
assert(hasLog(cC.logs, "Disconnected before voting response arrived"))
net.deferDelivery = false

-- Clean shutdown and full restart -> resets cleanly to Round 1 with 0 orphan subscriptions.
net:disconnectClient(PLAYER_A)
net:disconnectClient(PLAYER_B)
net:disconnectClient(OPERATOR)
net:stopServer()
net:startServer()
local cA2 = net:connectClient(PLAYER_A)
assert(net:runCommand(PLAYER_A, "results").message:find("Round 1 (open) | What should the next activity be? | 1) Street racing: 0, 2) Exploration: 0, 3) Free roam: 0 | Total: 0", 1, true))
net:disconnectClient(PLAYER_A)
net:stopServer()

-- =========================================================================
-- REQUEST LIFECYCLE REGRESSION SUITE (16 EXPLICIT CASES)
-- =========================================================================
local lc = newCluster()
lc:grantPlayer(OPERATOR, "voting.admin")
lc:startServer()

local lcA = lc:connectClient(PLAYER_A)
local lcB = lc:connectClient(PLAYER_B)
local lcC = lc:connectClient(PLAYER_C)
local lcOp = lc:connectClient(OPERATOR)

-- Case 1: Immediate (synchronous) successful completion.
lc.deferDelivery = false
lcA.logs = {}
assert(lc:runCommand(PLAYER_A, "1").success)
assert(hasLog(lcA.logs, "Vote accepted for option 1 (Round 1 total: 1 | 1:1, 2:0, 3:0)"))
assert(countKeys(lcA.tasks) == 0, "Case 1 must leave 0 tasks")

-- Case 2: Immediate (synchronous) server rejection (duplicate vote -> server conflict, totals unchanged).
lcA.logs = {}
assert(lc:runCommand(PLAYER_A, "2").success)
assert(hasLog(lcA.logs, "Vote action rejected (conflict): You have already voted in round 1"))
assert(lc:runCommand(PLAYER_A, "results").data.total == 1, "Rejected vote must not alter authoritative totals")
assert(countKeys(lcA.tasks) == 0, "Case 2 must leave 0 tasks")

-- Case 3: Immediate transport rejection (Network.Request returns failure before scheduling).
lcB.logs = {}
lcB.nextTransportReject = fail("rate_limited", "Too many requests")
local rejRes = lc:runCommand(PLAYER_B, "2")
assert(not rejRes.success and rejRes.code == "rate_limited")
assert(hasLog(lcB.logs, "Could not send voting request: Too many requests"))
assert(countKeys(lcB.tasks) == 0, "Case 3 must leave 0 tasks")
-- Next request after immediate transport rejection must succeed cleanly.
lcB.logs = {}
assert(lc:runCommand(PLAYER_B, "2").success)
assert(hasLog(lcB.logs, "Vote accepted for option 2 (Round 1 total: 2 | 1:1, 2:1, 3:0)"))

-- Case 4: Multiple sequential requests from the same player (invalid option -> valid vote -> duplicate).
lcC.logs = {}
assert(lc:runCommand(PLAYER_C, "9").success)
assert(hasLog(lcC.logs, "Vote action rejected (invalid_arguments): Invalid option 9"))
assert(lc:runCommand(PLAYER_C, "results").data.total == 2)
lcC.logs = {}
assert(lc:runCommand(PLAYER_C, "3").success)
assert(hasLog(lcC.logs, "Vote accepted for option 3 (Round 1 total: 3 | 1:1, 2:1, 3:1)"))
lcC.logs = {}
assert(lc:runCommand(PLAYER_C, "1").success)
assert(hasLog(lcC.logs, "Vote action rejected (conflict): You have already voted in round 1"))
assert(lc:runCommand(PLAYER_C, "results").data.total == 3)
assert(countKeys(lcC.tasks) == 0, "Case 4 must leave 0 tasks")

-- Reset to Round 2 for asynchronous lifecycle cases.
assert(lc:runCommand(OPERATOR, "reset").success)
assert(lc:runCommand(PLAYER_A, "results").data.round == 2 and lc:runCommand(PLAYER_A, "results").data.total == 0)

-- Case 5 & 6: Pending asynchronous request + duplicate submission while pending.
lc.deferDelivery = true
lcA.logs = {}
assert(lc:runCommand(PLAYER_A, "1").success)
assert(countKeys(lcA.tasks) == 1, "Case 5 must track 1 pending task")
local dupPending = lc:runCommand(PLAYER_A, "2")
assert(not dupPending.success and dupPending.code == "conflict", "Case 6 must block duplicate in-flight submission")
assert(countKeys(lcA.tasks) == 1, "Blocked duplicate must not spawn a second task")

-- Case 7: Successful deferred completion.
lc:flushNetwork()
assert(hasLog(lcA.logs, "Vote accepted for option 1 (Round 2 total: 1 | 1:1, 2:0, 3:0)"))
assert(countKeys(lcA.tasks) == 0, "Case 7 must clear task on completion")

-- Case 8: Deferred rejection (duplicate vote delivered asynchronously; totals unchanged).
lcA.logs = {}
assert(lc:runCommand(PLAYER_A, "3").success)
assert(countKeys(lcA.tasks) == 1)
lc:flushNetwork()
assert(hasLog(lcA.logs, "Vote action rejected (conflict): You have already voted in round 2"))
assert(lc:runCommand(PLAYER_A, "results").data.total == 1)
assert(countKeys(lcA.tasks) == 0, "Case 8 must clear task on deferred rejection")

-- Case 9: Timeout followed by another valid request.
lcB.logs = {}
assert(lc:runCommand(PLAYER_B, "2").success)
assert(countKeys(lcB.tasks) == 1)
assert(lc:failPendingClientRequest(PLAYER_B, "timeout", "Request timed out") == 1)
assert(hasLog(lcB.logs, "Voting request timed out; run /vote results to check current state"))
assert(countKeys(lcB.tasks) == 0, "Case 9 timeout must release task")
-- Subsequent valid vote after timeout must succeed.
lcB.logs = {}
assert(lc:runCommand(PLAYER_B, "2").success)
lc:flushNetwork()
assert(hasLog(lcB.logs, "Vote accepted for option 2 (Round 2 total: 2 | 1:1, 2:1, 3:0)"))
assert(countKeys(lcB.tasks) == 0)

-- Case 10: Cancellation followed by another valid request.
lcC.logs = {}
assert(lc:runCommand(PLAYER_C, "3").success)
assert(countKeys(lcC.tasks) == 1)
assert(lc:failPendingClientRequest(PLAYER_C, "cancelled", "Cancelled by runtime") == 1)
assert(hasLog(lcC.logs, "Voting request was cancelled"))
assert(countKeys(lcC.tasks) == 0, "Case 10 cancellation must release task")
-- Subsequent valid request after cancellation must succeed.
lcC.logs = {}
assert(lc:runCommand(PLAYER_C, "3").success)
lc:flushNetwork()
assert(hasLog(lcC.logs, "Vote accepted for option 3 (Round 2 total: 3 | 1:1, 2:1, 3:1)"))
assert(countKeys(lcC.tasks) == 0)

-- Reset to Round 3 for disconnect, reconnect, shutdown, and stale-callback cases.
lc.deferDelivery = false
assert(lc:runCommand(OPERATOR, "reset").success)
assert(lc:runCommand(PLAYER_A, "results").data.round == 3 and lc:runCommand(PLAYER_A, "results").data.total == 0)

-- Case 11 & 12: Disconnect during pending request (via session drop cancelling task) + reconnect following cancellation.
lc.deferDelivery = true
lcB.logs = {}
local cancelledBefore = lcB.cancelledTasks
assert(lc:runCommand(PLAYER_B, "2").success)
assert(countKeys(lcB.tasks) == 1)
local staleDropCb = lcB.lastRequestCallback
lc:simulateSessionDrop(PLAYER_B, "link_lost")
assert(lcB.cancelledTasks == cancelledBefore + 1, "Case 11 disconnect must cancel pending task")
assert(countKeys(lcB.tasks) == 0, "Case 11 must leave 0 tasks")
assert(hasLog(lcB.logs, "Voting disconnected: link_lost"))
-- Attempting to vote while disconnected fails cleanly with disconnected.
local discAttempt = lc:runCommand(PLAYER_B, "2")
assert(not discAttempt.success and discAttempt.code == "disconnected")
-- Reconnect following cancellation -> subsequent valid vote succeeds!
lc:simulateSessionRestore(PLAYER_B)
lcB.logs = {}
assert(lc:runCommand(PLAYER_B, "2").success)
assert(countKeys(lcB.tasks) == 1)
-- Case 15 (part A): Late callback from older cancelled request while newer request is pending must NOT clear or interfere!
staleDropCb(ok({ round = 3, option = 1, count1 = 99, count2 = 0, count3 = 0, total = 99, status = "open" }))
assert(not hasLog(lcB.logs, "Vote accepted for option 1"), "Stale callback must not log for superseded request")
assert(countKeys(lcB.tasks) == 1, "Stale callback must not clear newer pending request")
local stillInFlight = lc:runCommand(PLAYER_B, "3")
assert(not stillInFlight.success and stillInFlight.code == "conflict", "Newer request must remain protected after stale callback")
lc:flushNetwork()
assert(hasLog(lcB.logs, "Vote accepted for option 2 (Round 3 total: 1 | 1:0, 2:1, 3:0)"))
assert(countKeys(lcB.tasks) == 0)

-- Case 15 (part B): Late callback from a timed-out older request after a newer request starts.
lcA.logs = {}
assert(lc:runCommand(PLAYER_A, "1").success)
local staleTimeoutCb = lcA.lastRequestCallback
assert(lc:failPendingClientRequest(PLAYER_A, "timeout", "Timed out") == 1)
assert(countKeys(lcA.tasks) == 0)
lcA.logs = {}
assert(lc:runCommand(PLAYER_A, "1").success)
assert(countKeys(lcA.tasks) == 1)
-- Deliver stale failure callback from Request 1 while Request 2 is active.
staleTimeoutCb(fail("conflict", "Stale old error"))
assert(not hasLog(lcA.logs, "Stale old error"), "Stale older callback must be ignored")
assert(countKeys(lcA.tasks) == 1, "Active request must remain tracked")
assert(not lc:runCommand(PLAYER_A, "3").success, "Duplicate protection must remain active for Request 2")
lc:flushNetwork()
assert(hasLog(lcA.logs, "Vote accepted for option 1 (Round 3 total: 2 | 1:1, 2:1, 3:0)"))
assert(countKeys(lcA.tasks) == 0)

-- Case 13 & 14: Resource shutdown (OnStop) during pending request + late callback following shutdown.
lcC.logs = {}
local cancelledC = lcC.cancelledTasks
assert(lc:runCommand(PLAYER_C, "3").success)
assert(countKeys(lcC.tasks) == 1)
local lateShutdownCb = lcC.lastRequestCallback
lc:stopClientOnly(PLAYER_C)
assert(lcC.cancelledTasks == cancelledC + 1, "Case 13 OnStop must cancel pending task")
assert(countKeys(lcC.tasks) == 0, "Case 13 OnStop must leave 0 tasks")
local logCountAfterStop = #lcC.logs
lateShutdownCb(ok({ round = 3, option = 3, count1 = 1, count2 = 1, count3 = 1, total = 3, status = "open" }))
lateShutdownCb(fail("timeout", "Late timeout after stop"))
assert(#lcC.logs == logCountAfterStop, "Case 14 late callback after shutdown must not log or mutate stopped resource")
assert(countKeys(lcC.tasks) == 0)

-- Case 16: Zero orphaned tasks, subscriptions, commands, or routes after full cleanup.
lc.deferDelivery = false
lc:disconnectClient(PLAYER_A)
lc:disconnectClient(PLAYER_B)
lc:disconnectClient(OPERATOR)
lc:stopServer()
for _, client in pairs(lc.clients) do
    assert(countKeys(client.tasks) == 0, "Orphan task remained on client " .. client.playerId)
    assert(countKeys(client.subs) == 0, "Orphan subscription remained on client " .. client.playerId)
    assert(countKeys(client.commands) == 0, "Orphan command remained on client " .. client.playerId)
end

-- =========================================================================
-- ATOMIC STATE.BATCHSET TRANSACTION REGRESSION SUITE
-- =========================================================================
local at = newCluster()
at:grantPlayer(OPERATOR, "voting.admin")
at:startServer()

-- Startup must initialize both voting.private and voting.public atomically via BatchSet.
assert(at.batchSetCalls == 1, "initializeState must use 1 atomic BatchSet")
local atA = at:connectClient(PLAYER_A)
local atB = at:connectClient(PLAYER_B)
local atOp = at:connectClient(OPERATOR)

local function bumpKeyRevision(cluster, storeKey)
    cluster.revision = cluster.revision + 1
    cluster.stateStore[storeKey].revision = cluster.revision
    return cluster.revision
end

-- 1. Valid atomic vote: increments batchSetCalls by 1 (not CompareAndSet) and keeps public/private aligned.
local batchBefore = at.batchSetCalls
local casBefore = at.compareAndSetCalls
atA.logs = {}
assert(at:runCommand(PLAYER_A, "1").success)
assert(at.batchSetCalls == batchBefore + 1, "Accepted vote must commit via single State.BatchSet")
assert(at.compareAndSetCalls == casBefore, "Accepted vote must not use split CompareAndSet calls")
assert(hasLog(atA.logs, "Vote accepted for option 1 (Round 1 total: 1 | 1:1, 2:0, 3:0)"))
assert(at.stateStore["server::voting.private"].value.voters[PLAYER_A] == 1)
assert(at.stateStore["global::voting.public"].value.total == 1)

-- 2. Private revision mismatch during vote -> atomic conflict, zero partial writes.
atB.logs = {}
local pubRevBefore = at.stateStore["global::voting.public"].revision
local bumpedPrivRev = nil
at.beforeBatchSetHook = function(cl)
    bumpedPrivRev = bumpKeyRevision(cl, "server::voting.private")
end
assert(at:runCommand(PLAYER_B, "2").success)
assert(hasLog(atB.logs, "Vote action rejected (conflict): Could not commit vote atomically"))
assert(at.stateStore["server::voting.private"].value.voters[PLAYER_B] == nil, "Private mismatch must NOT record voter")
assert(at.stateStore["global::voting.public"].value.total == 1, "Private mismatch must NOT increment public total")
assert(at.stateStore["global::voting.public"].revision == pubRevBefore, "Public revision must remain untouched")
assert(at.stateStore["server::voting.private"].revision == bumpedPrivRev)

-- 3. Public revision mismatch during vote -> atomic conflict, NEVER records voter without updating total!
atB.logs = {}
privRevBefore = at.stateStore["server::voting.private"].revision
at.beforeBatchSetHook = function(cl)
    bumpKeyRevision(cl, "global::voting.public")
end
assert(at:runCommand(PLAYER_B, "2").success)
assert(hasLog(atB.logs, "Vote action rejected (conflict): Could not commit vote atomically"))
assert(at.stateStore["server::voting.private"].value.voters[PLAYER_B] == nil, "Public mismatch must NEVER record private vote without public total")
assert(at.stateStore["server::voting.private"].revision == privRevBefore, "Private revision must remain untouched on public mismatch")
assert(at.stateStore["global::voting.public"].value.total == 1, "Public total must remain 1")

-- 4. Failed state transaction (quota_exceeded) -> atomic failure, zero mutation to private or public state.
atB.logs = {}
privRevBefore = at.stateStore["server::voting.private"].revision
pubRevBefore = at.stateStore["global::voting.public"].revision
at.nextBatchSetError = fail("quota_exceeded", "Simulated state quota exhaustion")
assert(at:runCommand(PLAYER_B, "2").success)
assert(hasLog(atB.logs, "Vote action rejected (quota_exceeded): Could not commit vote atomically"))
assert(at.stateStore["server::voting.private"].value.voters[PLAYER_B] == nil, "Failed transaction must NOT record voter")
assert(at.stateStore["global::voting.public"].value.total == 1, "Failed transaction must NOT update public total")
assert(at.stateStore["server::voting.private"].revision == privRevBefore)
assert(at.stateStore["global::voting.public"].revision == pubRevBefore)

-- Retry after failed transactions succeeds cleanly because Player B was never partially recorded!
atB.logs = {}
assert(at:runCommand(PLAYER_B, "2").success)
assert(hasLog(atB.logs, "Vote accepted for option 2 (Round 1 total: 2 | 1:1, 2:1, 3:0)"))
assert(at.stateStore["server::voting.private"].value.voters[PLAYER_B] == 2)
assert(at.stateStore["global::voting.public"].value.total == 2)
-- Public state consistency across all clients + strict private voter isolation.
local pubVal = at.stateStore["global::voting.public"].value
assert(pubVal.voters == nil and pubVal.auditTag == nil and pubVal.connected == nil, "Private fields must never appear in voting.public")
assert(at:runCommand(PLAYER_A, "results").message == at:runCommand(PLAYER_B, "results").message)
assert(atA.env.Forma.State.GetScoped({ scope = "server", key = "voting.private" }).code == "permission_denied")
assert(atA.env.Forma.State.SubscribeScoped({ scope = "server", key = "voting.private" }, function() end).code == "permission_denied")

-- 5. Failed round reset (private mismatch, public mismatch, and transaction error) must NEVER diverge round numbers!
atOp.logs = {}
at.beforeBatchSetHook = function(cl)
    bumpKeyRevision(cl, "server::voting.private")
end
assert(at:runCommand(OPERATOR, "reset").success)
assert(hasLog(atOp.logs, "Vote action rejected (conflict): Could not reset round atomically"))
assert(at.stateStore["server::voting.private"].value.round == 1)
assert(at.stateStore["global::voting.public"].value.round == 1)
assert(at.stateStore["server::voting.private"].value.voters[PLAYER_A] == 1)
assert(at.stateStore["server::voting.private"].value.voters[PLAYER_B] == 2)
assert(at.stateStore["global::voting.public"].value.total == 2)

atOp.logs = {}
at.beforeBatchSetHook = function(cl)
    bumpKeyRevision(cl, "global::voting.public")
end
assert(at:runCommand(OPERATOR, "reset").success)
assert(hasLog(atOp.logs, "Vote action rejected (conflict): Could not reset round atomically"))
assert(at.stateStore["server::voting.private"].value.round == 1, "Failed reset must keep private round == public round")
assert(at.stateStore["global::voting.public"].value.round == 1)
assert(at.stateStore["server::voting.private"].value.voters[PLAYER_A] == 1, "Failed reset must preserve private voter records")
assert(at.stateStore["global::voting.public"].value.total == 2, "Failed reset must preserve public totals")

atOp.logs = {}
at.nextBatchSetError = fail("unavailable", "Simulated state store unavailable")
assert(at:runCommand(OPERATOR, "reset").success)
assert(hasLog(atOp.logs, "Vote action rejected (unavailable): Could not reset round atomically"))
assert(at.stateStore["server::voting.private"].value.round == 1)
assert(at.stateStore["global::voting.public"].value.round == 1)
assert(at.stateStore["global::voting.public"].value.total == 2)

-- Subsequent valid atomic reset advances BOTH private and public rounds cleanly to Round 2.
batchBefore = at.batchSetCalls
casBefore = at.compareAndSetCalls
atOp.logs = {}
assert(at:runCommand(OPERATOR, "reset").success)
assert(at.batchSetCalls == batchBefore + 1, "Round reset must commit via single State.BatchSet")
assert(at.compareAndSetCalls == casBefore, "Round reset must not use split CompareAndSet calls")
assert(hasLog(atOp.logs, "Round reset accepted: now on round 2 (open)"))
assert(at.stateStore["server::voting.private"].value.round == 2)
assert(at.stateStore["global::voting.public"].value.round == 2)
assert(countKeys(at.stateStore["server::voting.private"].value.voters) == 0)
assert(at.stateStore["global::voting.public"].value.total == 0)
assert(at:runCommand(PLAYER_A, "results").data.round == 2)
assert(at:runCommand(PLAYER_B, "results").data.round == 2)

at:disconnectClient(PLAYER_A)
at:disconnectClient(PLAYER_B)
at:disconnectClient(OPERATOR)
at:stopServer()

-- =========================================================================
-- 09D PACKAGE SETTINGS BEHAVIOR SUITE (ZERO LUA EDITS)
-- =========================================================================
local cfg = newCluster()
cfg:grantPlayer(OPERATOR, "voting.admin")
cfg.configPublic["voting.question"] = "Pick the next circuit"
cfg.configPublic["voting.option1"] = "Canyon Sprint"
cfg.configPublic["voting.option2"] = "Harbor Drift"
cfg.configPublic["voting.option3"] = "City Loop"
cfg.configPublic["voting.min_votes_to_close"] = 2
cfg.configPublic["voting.allow_tie_close"] = false
cfg.configServer["voting.announce_peer_events"] = false
cfg.configServer["voting.audit_tag"] = "custom-09d-audit"
cfg:startServer()

local cfgA = cfg:connectClient(PLAYER_A)
local cfgB = cfg:connectClient(PLAYER_B)
local cfgC = cfg:connectClient(PLAYER_C)
local cfgOp = cfg:connectClient(OPERATOR)

-- announce_peer_events = false suppresses peer connection logs.
assert(not hasLog(cfg.serverLogs, "Voting peer "), "announce_peer_events=false must suppress peer presence logs")

-- Custom question & options from config take effect without modifying Lua.
local cfgRes0 = cfg:runCommand(PLAYER_A, "results")
assert(cfgRes0.message:find("Pick the next circuit | 1) Canyon Sprint: 0, 2) Harbor Drift: 0, 3) City Loop: 0", 1, true))
assert(cfg.stateStore["server::voting.private"].value.auditTag == "custom-09d-audit")
assert(cfg.stateStore["global::voting.public"].value.auditTag == nil)

-- min_votes_to_close = 2 rejects closing when only 1 vote has been cast.
assert(cfg:runCommand(PLAYER_A, "1").success)
cfgOp.logs = {}
assert(cfg:runCommand(OPERATOR, "close").success)
assert(hasLog(cfgOp.logs, "Vote action rejected (conflict): At least 2 votes are required before closing round 1"))
assert(cfg.stateStore["global::voting.public"].value.status == "open")

-- allow_tie_close = false rejects closing when votes are tied (1 vs 1).
assert(cfg:runCommand(PLAYER_B, "2").success)
cfgOp.logs = {}
assert(cfg:runCommand(OPERATOR, "close").success)
assert(hasLog(cfgOp.logs, "Vote action rejected (conflict): Cannot close round 1 while top options are tied"))
assert(cfg.stateStore["global::voting.public"].value.status == "open")

-- Breaking the tie (2 vs 1) allows closing cleanly.
assert(cfg:runCommand(PLAYER_C, "1").success)
cfgOp.logs = {}
assert(cfg:runCommand(OPERATOR, "close").success)
assert(hasLog(cfgOp.logs, "Round 1 closed: Canyon Sprint (3 votes)"))
assert(cfg.stateStore["global::voting.public"].value.status == "closed")

cfg:disconnectClient(PLAYER_A)
cfg:disconnectClient(PLAYER_B)
cfg:disconnectClient(PLAYER_C)
cfg:disconnectClient(OPERATOR)
cfg:stopServer()

print("08P/09I multiplayer voting behavioral suite passed (11-step scenario + 16 request lifecycle + atomic State.BatchSet + 09D settings, 0 orphans)")

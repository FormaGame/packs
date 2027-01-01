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
    or "profile/experience/packages/voting/"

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
            logs = {},
            onStart = {},
            onStop = {},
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
                    if not c.connected then return fail("disconnected", "Not connected") end
                    local th = newHandle("task")
                    local task = { handle = th, cancelled = false, completed = false, done = done }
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
        local subCount = 0
        for _ in pairs(c.subs) do subCount = subCount + 1 end
        assert(subCount == 0, "Client left orphan subscriptions after OnStop")
        local cmdCount = 0
        for _ in pairs(c.commands) do cmdCount = cmdCount + 1 end
        assert(cmdCount == 0, "Client left orphan commands after OnStop")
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

print("08P multiplayer voting behavioral suite passed (11-step scenario + all edge/lifecycle cases, 0 orphans)")

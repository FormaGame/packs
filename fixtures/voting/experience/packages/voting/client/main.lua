-- Multiplayer voting client script (Forma Framework 1.0.0).
-- Presentation and request submission only; never modifies state directly.

local function must(result, label)
    assert(result and result.success, (label or "Forma call failed") .. ": " .. tostring(result and result.code) .. " " .. tostring(result and result.message))
    return result.data
end

local function ok(message, data)
    Forma.Log.Info(message)
    return {
        success = true,
        code = "ok",
        message = message,
        data = data,
    }
end

local function fail(code, message)
    Forma.Log.Warn(message)
    return {
        success = false,
        code = code,
        message = message,
    }
end

local running = true
local cachedState = nil
local cachedRevision = 0
local nextRequestId = 0
local activeRequestId = nil
local inFlightTask = nil
local subscriptions = {}
local commandRegistered = false

local function readPublicState()
    local snap = Forma.State.GetScoped(VotingConfig.publicStateAddress)
    if snap.success and type(snap.data) == "table" and type(snap.data.value) == "table" then
        cachedState = snap.data.value
        cachedRevision = snap.data.revision or cachedRevision
        return cachedState, cachedRevision
    end
    return cachedState, cachedRevision
end

local function clearPendingTask()
    local handle = inFlightTask
    activeRequestId = nil
    inFlightTask = nil
    if handle ~= nil then
        Forma.Tasks.Cancel(handle)
    end
end

local function showUsage()
    return "Usage: /vote, /vote 1, /vote 2, /vote 3, /vote results (operators: /vote close, /vote reset)"
end

local function isMultiplayerConnected()
    local session = Forma.Session.Get()
    if not session.success or type(session.data) ~= "table" then
        return false, "Session unavailable"
    end
    if session.data.mode == "standalone" then
        return false, "Voting requires a multiplayer server session"
    end
    if session.data.active == false then
        return false, "Not connected to an active multiplayer session"
    end
    return true, ""
end

local function submitRequest(topic, payload, onSuccessMessage)
    if not running then
        return fail("resource_stopping", "Voting client is stopping")
    end

    local connected, reason = isMultiplayerConnected()
    if not connected then
        return fail("disconnected", reason)
    end

    if activeRequestId ~= nil or inFlightTask ~= nil then
        return fail("conflict", "A voting request is already in progress; please wait")
    end

    nextRequestId = nextRequestId + 1
    local requestId = nextRequestId
    local settled = false
    activeRequestId = requestId

    local req = Forma.Network.Request(topic, payload, function(result)
        -- Guard against duplicate/late callbacks, callbacks from cancelled or
        -- superseded requests, and callbacks arriving after OnStop.
        if settled or activeRequestId ~= requestId then
            return
        end
        settled = true
        activeRequestId = nil
        inFlightTask = nil

        if not running then
            return
        end

        if type(result) ~= "table" then
            Forma.Log.Warn("Voting request failed with invalid response")
            return
        end

        if result.success then
            Forma.Log.Info(onSuccessMessage(result))
        elseif result.code == "timeout" then
            Forma.Log.Warn("Voting request timed out; run /vote results to check current state")
        elseif result.code == "disconnected" then
            Forma.Log.Warn("Disconnected before voting response arrived")
        elseif result.code == "cancelled" or result.code == "canceled" then
            Forma.Log.Warn("Voting request was cancelled")
        elseif result.code == "permission_denied" then
            Forma.Log.Warn("Vote action denied: " .. tostring(result.message ~= "" and result.message or result.code))
        else
            Forma.Log.Warn("Vote action rejected (" .. tostring(result.code) .. "): " .. tostring(result.message))
        end
    end)

    if not req or not req.success then
        if activeRequestId == requestId then
            activeRequestId = nil
            inFlightTask = nil
        end
        settled = true
        local code = (req and req.code) or "unavailable"
        local msg = (req and req.message and req.message ~= "" and req.message) or code
        return fail(code, "Could not send voting request: " .. tostring(msg))
    end

    -- Only retain the task handle when this exact request is still pending.
    -- Synchronous completions clear activeRequestId and set settled before
    -- Network.Request returns, so completed handles are never restored.
    if not settled and activeRequestId == requestId then
        if not running then
            activeRequestId = nil
            if req.data ~= nil then
                Forma.Tasks.Cancel(req.data)
            end
        else
            inFlightTask = req.data
        end
    end

    return ok("Voting request sent (" .. topic .. ")")
end

local function handleVoteCommand(ctx)
    if not running then
        return fail("resource_stopping", "Voting client is stopping")
    end

    local action = ctx and ctx.args and ctx.args.action
    if action == nil or action == "" then
        local state = readPublicState()
        if not state then
            return ok("Waiting for server voting state. " .. showUsage())
        end
        return ok(VotingConfig.formatResults(state) .. " | " .. showUsage())
    end

    if action == "results" then
        local state, rev = readPublicState()
        if not state then
            return fail("unavailable", "Voting results are not synchronized yet")
        end
        return ok(VotingConfig.formatResults(state) .. " (rev " .. tostring(rev) .. ")", {
            round = state.round,
            total = state.total,
            status = state.status,
            revision = rev,
        })
    end

    if action == "reset" then
        local connected, reason = isMultiplayerConnected()
        if not connected then
            return fail("disconnected", reason)
        end
        local state = readPublicState()
        if not state or not VotingConfig.isValidRound(state.round) then
            return fail("unavailable", "Cannot reset before voting state is synchronized")
        end
        return submitRequest(
            VotingConfig.topics.reset,
            { round = state.round },
            function(result)
                return string.format("Round reset accepted: now on round %d (%s)", result.data.round, result.data.status)
            end
        )
    end

    if action == "close" then
        local connected, reason = isMultiplayerConnected()
        if not connected then
            return fail("disconnected", reason)
        end
        local state = readPublicState()
        if not state or not VotingConfig.isValidRound(state.round) then
            return fail("unavailable", "Cannot close before voting state is synchronized")
        end
        return submitRequest(
            VotingConfig.topics.close,
            { round = state.round },
            function(result)
                return string.format(
                    "Round %d closed: %s (%d votes)",
                    result.data.round,
                    result.data.winnerLabel,
                    result.data.total
                )
            end
        )
    end

    local parsed = tonumber(action)
    if parsed ~= nil and math.type(parsed) == "integer" and tostring(parsed) == action then
        local connected, reason = isMultiplayerConnected()
        if not connected then
            return fail("disconnected", reason)
        end
        local state = readPublicState()
        if not state or not VotingConfig.isValidRound(state.round) then
            return fail("unavailable", "Cannot vote before voting state is synchronized")
        end
        return submitRequest(
            VotingConfig.topics.cast,
            { round = state.round, option = parsed },
            function(result)
                return string.format(
                    "Vote accepted for option %d (Round %d total: %d | 1:%d, 2:%d, 3:%d)",
                    result.data.option,
                    result.data.round,
                    result.data.total,
                    result.data.count1,
                    result.data.count2,
                    result.data.count3
                )
            end
        )
    end

    return fail("invalid_arguments", "Unknown vote argument '" .. tostring(action) .. "'. " .. showUsage())
end

local stateSub = must(Forma.State.SubscribeScoped(VotingConfig.publicStateAddress, function(_, value)
    if not running or type(value) ~= "table" then
        return
    end
    cachedState = value
    Forma.Log.Info("Voting update: " .. VotingConfig.formatResults(value))
end), "State.SubscribeScoped(voting.public)")
subscriptions[#subscriptions + 1] = stateSub

local sessionSub = must(Forma.Session.OnChange(function(session)
    if not running then
        return
    end
    if type(session) == "table" and session.active == false then
        clearPendingTask()
        cachedState = nil
        cachedRevision = 0
        Forma.Log.Info("Voting session inactive; cleared local vote cache")
    end
end), "Session.OnChange")
subscriptions[#subscriptions + 1] = sessionSub

-- Network disconnect event is only active during networked sessions.
local disconnectSub = Forma.NativeEvents.Subscribe("network.disconnected", {}, function(event)
    if not running then
        return
    end
    clearPendingTask()
    cachedState = nil
    cachedRevision = 0
    local reason = (type(event) == "table" and event.reason) or "unknown"
    Forma.Log.Warn("Voting disconnected: " .. tostring(reason))
end)
if disconnectSub.success and disconnectSub.data ~= nil then
    subscriptions[#subscriptions + 1] = disconnectSub.data
end

must(Forma.Commands.Register("vote", {
    description = "View or participate in the server-authoritative activity vote",
    arguments = {
        {
            name = "action",
            type = "string",
            optional = true,
            description = "Option number (1-3), results, close, or reset",
        },
    },
    execute = handleVoteCommand,
}), "Commands.Register(vote)")
commandRegistered = true

must(Forma.Resources.OnStart(function()
    running = true
    local state = readPublicState()
    if state then
        Forma.Log.Info("Voting client synchronized: " .. VotingConfig.formatResults(state))
    else
        Forma.Log.Info("Voting client started")
    end
end), "Resources.OnStart")

must(Forma.Resources.OnStop(function()
    running = false
    clearPendingTask()
    for i = #subscriptions, 1, -1 do
        local handle = subscriptions[i]
        subscriptions[i] = nil
        Forma.Subscriptions.Unsubscribe(handle)
    end
    if commandRegistered then
        commandRegistered = false
        Forma.Commands.Unregister("vote")
    end
    cachedState = nil
    cachedRevision = 0
    Forma.Log.Info("Voting client stopped")
end), "Resources.OnStop")

-- Server-authoritative multiplayer voting resource (Forma Framework 1.0.0).
-- Owns round state, vote eligibility, tallies, private voter records, and resets.
-- Never trusts client-supplied identity, counts, or eligibility.

local function must(result, label)
    assert(result and result.success, (label or "Forma call failed") .. ": " .. tostring(result and result.code) .. " " .. tostring(result and result.message))
    return result.data
end

local function fail(code, message)
    return {
        success = false,
        code = code,
        message = message,
    }
end

local function readConfigString(key, fallback)
    local res = Forma.Config.Get(key, fallback)
    if res.success and type(res.data) == "string" and res.data ~= "" then
        return res.data
    end
    return fallback
end

local function readConfigInteger(key, fallback, minVal, maxVal)
    local res = Forma.Config.Get(key, fallback)
    if res.success and VotingConfig.isInteger(res.data) then
        if (minVal == nil or res.data >= minVal) and (maxVal == nil or res.data <= maxVal) then
            return res.data
        end
    end
    return fallback
end

local function readConfigBoolean(key, fallback)
    local res = Forma.Config.Get(key, fallback)
    if res.success and type(res.data) == "boolean" then
        return res.data
    end
    return fallback
end

local function copyMap(tbl)
    local out = {}
    if type(tbl) == "table" then
        for k, v in pairs(tbl) do
            out[k] = v
        end
    end
    return out
end

local function validSender(context)
    if type(context) ~= "table" or type(context.sender) ~= "string" or context.sender == "" then
        return nil
    end
    return context.sender
end

local function checkPermission(permission, sender)
    local access = Forma.Permissions.Has(permission, sender)
    if not access.success then
        return false, access.code, access.message
    end
    if not access.data then
        return false, "permission_denied", "Missing permission: " .. permission
    end
    return true, "ok", ""
end

local runtimeInfo = Forma.Runtime.GetInfo()
if not runtimeInfo.success or runtimeInfo.data.role ~= "server" then
    Forma.Log.Warn("demo.voting server script loaded outside server role; skipping server registration")
    return
end

local running = true
local subscriptions = {}

local question = readConfigString("voting.question", VotingConfig.defaultQuestion)
local options = {
    readConfigString("voting.option1", VotingConfig.defaultOptions[1]),
    readConfigString("voting.option2", VotingConfig.defaultOptions[2]),
    readConfigString("voting.option3", VotingConfig.defaultOptions[3]),
}
local minVotesToClose = readConfigInteger("voting.min_votes_to_close", 0, 0, 128)
local allowTieClose = readConfigBoolean("voting.allow_tie_close", true)
local announcePeerEvents = readConfigBoolean("voting.announce_peer_events", true)
local auditTag = readConfigString("voting.audit_tag", "default-server-audit")

local function makePublicState(round, status, counts, total, winner, winnerLabel)
    return {
        round = round,
        status = status,
        question = question,
        options = { options[1], options[2], options[3] },
        counts = { counts[1], counts[2], counts[3] },
        total = total,
        winner = winner,
        winnerLabel = winnerLabel,
    }
end

local function currentRevisionOrZero(address)
    local res = Forma.State.GetScoped(address)
    if res.success and type(res.data) == "table" and type(res.data.revision) == "number" then
        return res.data.revision
    end
    return 0
end

local function initializeState()
    local privRev = currentRevisionOrZero(VotingConfig.privateStateAddress)
    local pubRev = currentRevisionOrZero(VotingConfig.publicStateAddress)
    must(Forma.State.BatchSet({
        {
            address = VotingConfig.privateStateAddress,
            revision = privRev,
            value = {
                round = 1,
                voters = {},
                connected = {},
                resetCount = 0,
                auditTag = auditTag,
                markerPresent = (type(VotingServerMarker) == "string"),
            },
        },
        {
            address = VotingConfig.publicStateAddress,
            revision = pubRev,
            value = makePublicState(1, "open", { 0, 0, 0 }, 0, 0, ""),
        },
    }), "State.BatchSet(initialize)")
end

local function readAuthoritativeSnapshots()
    local pub = Forma.State.GetScoped(VotingConfig.publicStateAddress)
    if not pub.success then
        return nil, nil, fail(pub.code, "Public voting state unavailable")
    end
    local priv = Forma.State.GetScoped(VotingConfig.privateStateAddress)
    if not priv.success then
        return nil, nil, fail(priv.code, "Private voting state unavailable")
    end
    return pub.data, priv.data, nil
end

local function handleCastVote(context, payload)
    if not running then
        return fail("resource_stopping", "Voting service is stopping")
    end

    local sender = validSender(context)
    if not sender then
        return fail("permission_denied", "Missing authoritative player identity")
    end

    local allowed, errCode, errMsg = checkPermission(VotingConfig.permissions.vote, sender)
    if not allowed then
        return fail(errCode, errMsg)
    end

    if type(payload) ~= "table"
        or not VotingConfig.isInteger(payload.round)
        or not VotingConfig.isInteger(payload.option)
    then
        return fail("invalid_payload", "Expected integer round and option")
    end

    local pubSnap, privSnap, snapErr = readAuthoritativeSnapshots()
    if snapErr then
        return snapErr
    end

    local pub = pubSnap.value
    local priv = privSnap.value

    if pub.status ~= "open" then
        return fail("conflict", "Round " .. tostring(pub.round) .. " is closed")
    end

    if payload.round ~= pub.round then
        return fail("conflict", "Incorrect round " .. tostring(payload.round) .. "; active round is " .. tostring(pub.round))
    end

    local option = payload.option
    if not VotingConfig.isValidOption(option) then
        return fail(
            "invalid_arguments",
            string.format(
                "Invalid option %s. Choose 1 (%s), 2 (%s), or 3 (%s).",
                tostring(option),
                options[1],
                options[2],
                options[3]
            )
        )
    end

    if priv.voters[sender] ~= nil then
        return fail("conflict", "You have already voted in round " .. tostring(pub.round))
    end

    local nextVoters = copyMap(priv.voters)
    nextVoters[sender] = option
    local nextPrivate = {
        round = priv.round,
        voters = nextVoters,
        connected = copyMap(priv.connected),
        resetCount = priv.resetCount,
        auditTag = priv.auditTag,
        markerPresent = priv.markerPresent,
    }

    local nextCounts = { pub.counts[1] or 0, pub.counts[2] or 0, pub.counts[3] or 0 }
    nextCounts[option] = nextCounts[option] + 1
    local nextTotal = (pub.total or 0) + 1
    local nextPublic = makePublicState(pub.round, "open", nextCounts, nextTotal, 0, "")

    local batchCommit = Forma.State.BatchSet({
        {
            address = VotingConfig.privateStateAddress,
            revision = privSnap.revision,
            value = nextPrivate,
        },
        {
            address = VotingConfig.publicStateAddress,
            revision = pubSnap.revision,
            value = nextPublic,
        },
    })
    if not batchCommit.success then
        return fail(batchCommit.code, "Could not commit vote atomically")
    end

    Forma.Log.Info(string.format(
        "Vote accepted: round=%d option=%d total=%d",
        pub.round,
        option,
        nextTotal
    ))

    return {
        success = true,
        code = "ok",
        message = "Vote recorded for " .. tostring(options[option]),
        data = {
            round = pub.round,
            option = option,
            count1 = nextCounts[1],
            count2 = nextCounts[2],
            count3 = nextCounts[3],
            total = nextTotal,
            status = "open",
        },
    }
end

local function handleCloseRound(context, payload)
    if not running then
        return fail("resource_stopping", "Voting service is stopping")
    end

    local sender = validSender(context)
    if not sender then
        return fail("permission_denied", "Missing authoritative player identity")
    end

    local allowed, errCode, errMsg = checkPermission(VotingConfig.permissions.admin, sender)
    if not allowed then
        return fail(errCode, errMsg)
    end

    if type(payload) ~= "table" or not VotingConfig.isInteger(payload.round) then
        return fail("invalid_payload", "Expected integer round")
    end

    local pubSnap, _, snapErr = readAuthoritativeSnapshots()
    if snapErr then
        return snapErr
    end

    local pub = pubSnap.value
    if payload.round ~= pub.round then
        return fail("conflict", "Incorrect round " .. tostring(payload.round) .. "; active round is " .. tostring(pub.round))
    end
    if pub.status ~= "open" then
        return fail("conflict", "Round " .. tostring(pub.round) .. " is already closed")
    end
    if (pub.total or 0) < minVotesToClose then
        return fail(
            "conflict",
            string.format("At least %d votes are required before closing round %d", minVotesToClose, pub.round)
        )
    end

    local winner, winnerLabel = VotingConfig.computeWinner(pub.counts, pub.options)
    if not allowTieClose and winnerLabel == "Tie" then
        return fail("conflict", "Cannot close round " .. tostring(pub.round) .. " while top options are tied")
    end
    local closedPublic = makePublicState(pub.round, "closed", pub.counts, pub.total, winner, winnerLabel)
    local commit = Forma.State.CompareAndSet(VotingConfig.publicStateAddress, pubSnap.revision, closedPublic)
    if not commit.success then
        return fail(commit.code, "Could not close round")
    end

    Forma.Log.Info(string.format(
        "Voting round closed: round=%d winner=%d total=%d",
        pub.round,
        winner,
        pub.total
    ))

    return {
        success = true,
        code = "ok",
        message = "Round " .. tostring(pub.round) .. " closed. Result: " .. winnerLabel,
        data = {
            round = pub.round,
            status = "closed",
            winner = winner,
            winnerLabel = winnerLabel,
            total = pub.total,
        },
    }
end

local function handleResetRound(context, payload)
    if not running then
        return fail("resource_stopping", "Voting service is stopping")
    end

    local sender = validSender(context)
    if not sender then
        return fail("permission_denied", "Missing authoritative player identity")
    end

    local allowed, errCode, errMsg = checkPermission(VotingConfig.permissions.admin, sender)
    if not allowed then
        return fail(errCode, errMsg)
    end

    if type(payload) ~= "table" or not VotingConfig.isInteger(payload.round) then
        return fail("invalid_payload", "Expected integer round")
    end

    local pubSnap, privSnap, snapErr = readAuthoritativeSnapshots()
    if snapErr then
        return snapErr
    end

    local pub = pubSnap.value
    local priv = privSnap.value
    if payload.round ~= pub.round then
        return fail("conflict", "Incorrect round " .. tostring(payload.round) .. "; active round is " .. tostring(pub.round))
    end

    local nextRound = pub.round + 1
    local nextPrivate = {
        round = nextRound,
        voters = {},
        connected = copyMap(priv.connected),
        resetCount = (priv.resetCount or 0) + 1,
        auditTag = priv.auditTag,
        markerPresent = priv.markerPresent,
    }
    local nextPublic = makePublicState(nextRound, "open", { 0, 0, 0 }, 0, 0, "")

    local batchCommit = Forma.State.BatchSet({
        {
            address = VotingConfig.privateStateAddress,
            revision = privSnap.revision,
            value = nextPrivate,
        },
        {
            address = VotingConfig.publicStateAddress,
            revision = pubSnap.revision,
            value = nextPublic,
        },
    })
    if not batchCommit.success then
        return fail(batchCommit.code, "Could not reset round atomically")
    end

    Forma.Log.Info(string.format("Voting round reset: round=%d", nextRound))

    return {
        success = true,
        code = "ok",
        message = "Started voting round " .. tostring(nextRound),
        data = {
            round = nextRound,
            status = "open",
        },
    }
end

local function trackSubscription(res, label)
    local handle = must(res, label)
    subscriptions[#subscriptions + 1] = handle
end

initializeState()

trackSubscription(
    Forma.Network.On(VotingConfig.topics.cast, VotingConfig.routes.cast, handleCastVote),
    "Network.On(vote.cast)"
)
trackSubscription(
    Forma.Network.On(VotingConfig.topics.close, VotingConfig.routes.close, handleCloseRound),
    "Network.On(vote.close)"
)
trackSubscription(
    Forma.Network.On(VotingConfig.topics.reset, VotingConfig.routes.reset, handleResetRound),
    "Network.On(vote.reset)"
)

-- Track connection presence in server-private state without erasing current-round votes.
-- A player who disconnects and reconnects during the same round keeps their recorded vote.
trackSubscription(
    Forma.Server.OnConnection(function(playerId, connected)
        if not running or type(playerId) ~= "string" or playerId == "" then
            return
        end
        local privRes = Forma.State.GetScoped(VotingConfig.privateStateAddress)
        if not privRes.success then
            return
        end
        local snap = privRes.data
        local nextConnected = copyMap(snap.value.connected)
        nextConnected[playerId] = (connected == true)
        local nextPrivate = {
            round = snap.value.round,
            voters = copyMap(snap.value.voters),
            connected = nextConnected,
            resetCount = snap.value.resetCount,
            auditTag = snap.value.auditTag,
            markerPresent = snap.value.markerPresent,
        }
        Forma.State.CompareAndSet(VotingConfig.privateStateAddress, snap.revision, nextPrivate)
        if announcePeerEvents then
            Forma.Log.Info(string.format(
                "Voting peer %s: connected=%s",
                playerId:sub(1, 8),
                tostring(connected == true)
            ))
        end
    end),
    "Server.OnConnection"
)

must(Forma.Resources.OnStart(function()
    running = true
    local session = Forma.Session.Get()
    local mode = (session.success and session.data and session.data.mode) or "server"
    Forma.Log.Info(string.format(
        "Voting server started (mode=%s, round=1, marker=%s)",
        tostring(mode),
        tostring(type(VotingServerMarker) == "string")
    ))
end), "Resources.OnStart")

must(Forma.Resources.OnStop(function()
    running = false
    for i = #subscriptions, 1, -1 do
        local handle = subscriptions[i]
        subscriptions[i] = nil
        Forma.Subscriptions.Unsubscribe(handle)
    end
    Forma.Log.Info("Voting server stopped")
end), "Resources.OnStop")

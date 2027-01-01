-- Shared voting definitions and pure helpers.
-- Runs independently on both client and server VMs with separate memory.
-- Never place server secrets or side effects in shared scripts.

VotingConfig = {
    defaultQuestion = "What should the next activity be?",
    defaultOptions = {
        "Street racing",
        "Exploration",
        "Free roam",
    },
    optionCount = 3,
    permissions = {
        vote = "voting.vote",
        admin = "voting.admin",
    },
    topics = {
        cast = "vote.cast",
        close = "vote.close",
        reset = "vote.reset",
    },
    routes = {
        cast = {
            fields = {
                round = "integer",
                option = "integer",
            },
        },
        close = {
            fields = {
                round = "integer",
            },
        },
        reset = {
            fields = {
                round = "integer",
            },
        },
    },
    publicStateAddress = {
        scope = "global",
        key = "voting.public",
    },
    privateStateAddress = {
        scope = "server",
        key = "voting.private",
    },
}

function VotingConfig.isInteger(value)
    return type(value) == "number" and math.type(value) == "integer"
end

function VotingConfig.isValidOption(option)
    return VotingConfig.isInteger(option) and option >= 1 and option <= VotingConfig.optionCount
end

function VotingConfig.isValidRound(round)
    return VotingConfig.isInteger(round) and round >= 1
end

function VotingConfig.computeWinner(counts, options)
    local bestIndex = 0
    local bestVotes = 0
    local tied = false
    for i = 1, VotingConfig.optionCount do
        local c = counts[i] or 0
        if c > bestVotes then
            bestVotes = c
            bestIndex = i
            tied = false
        elseif c == bestVotes and c > 0 then
            tied = true
        end
    end
    if bestVotes == 0 then
        return 0, "No votes"
    end
    if tied then
        return 0, "Tie"
    end
    return bestIndex, options[bestIndex] or ("Option " .. tostring(bestIndex))
end

function VotingConfig.formatResults(state)
    local options = state.options or VotingConfig.defaultOptions
    local counts = state.counts or { 0, 0, 0 }
    local parts = {}
    for i = 1, VotingConfig.optionCount do
        parts[i] = string.format("%d) %s: %d", i, tostring(options[i] or ""), counts[i] or 0)
    end
    local summary = string.format(
        "Round %d (%s) | %s | %s | Total: %d",
        state.round or 0,
        tostring(state.status or "unknown"),
        tostring(state.question or VotingConfig.defaultQuestion),
        table.concat(parts, ", "),
        state.total or 0
    )
    if state.status == "closed" and type(state.winnerLabel) == "string" and state.winnerLabel ~= "" then
        summary = summary .. " | Result: " .. state.winnerLabel
    end
    return summary
end

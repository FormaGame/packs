-- Minimal supported Forma Framework 1.0.0 blank creator client entry point.
-- Replace or extend these lifecycle hooks with your own client presentation logic.

local function must(result, label)
    assert(result and result.success, (label or "Forma call failed") .. ": " .. tostring(result and result.code) .. " " .. tostring(result and result.message))
    return result.data
end

must(Forma.Resources.OnStart(function()
    Forma.Log.Info("forma.empty client resource started")
end), "Resources.OnStart")

must(Forma.Resources.OnStop(function()
    Forma.Log.Info("forma.empty client resource stopped")
end), "Resources.OnStop")

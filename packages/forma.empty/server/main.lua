-- Minimal supported Forma Framework 1.0.0 blank creator server entry point.
-- Replace or extend these lifecycle hooks with your own server-authoritative logic.

local function must(result, label)
    assert(result and result.success, (label or "Forma call failed") .. ": " .. tostring(result and result.code) .. " " .. tostring(result and result.message))
    return result.data
end

local runtimeInfo = Forma.Runtime.GetInfo()
if not runtimeInfo.success or runtimeInfo.data.role ~= "server" then
    Forma.Log.Info("forma.empty server script skipped outside server role")
    return
end

must(Forma.Resources.OnStart(function()
    Forma.Log.Info("forma.empty server resource started (runtime=" .. tostring(runtimeInfo.data.version or "1.0.0") .. ")")
end), "Resources.OnStart")

must(Forma.Resources.OnStop(function()
    Forma.Log.Info("forma.empty server resource stopped")
end), "Resources.OnStop")

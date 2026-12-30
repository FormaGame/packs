assert(Forma.Resources.OnStart(function()
    for _, id in ipairs({"forma.hello", "forma.example-commands"}) do
        if not Forma.Resources.IsRunning(id) then
            Forma.Log.Warn(id .. " is not running")
        end
    end
end).success)

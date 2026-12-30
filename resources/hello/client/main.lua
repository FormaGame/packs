Forma.Log.Info("Loading hello resource")
local result = Forma.Commands.Register("hello", {
    description = "Say hello to Forma",
    execute = function(ctx)
        return {success = true, code = "ok", message = "Hello from Forma!",
                data = {resource = ctx.resource}}
    end
})
if not result.success then
    Forma.Log.Error(result.message)
    error(result.message)
end
assert(Forma.Resources.OnStart(function()
    Forma.Log.Info("Hello resource started")
end).success)
assert(Forma.Resources.OnStop(function()
    Forma.Log.Info("Hello resource stopped")
end).success)

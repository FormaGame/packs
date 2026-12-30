-- Starter smoke path resource matching SDK 1.0.0 examples/first-project.
local running = true

assert(Forma.Resources.OnStart(function()
    running = true
    Forma.Log.Info("Hello from demo.hello")
end).success)

assert(Forma.Resources.OnStop(function()
    running = false
    Forma.Commands.Unregister("hello")
    Forma.Log.Info("demo.hello stopped cleanly")
end).success)

assert(Forma.Commands.Register("hello", {
    description = "Print a greeting",
    arguments = {},
    execute = function()
        if not running then
            return {success = false, code = "resource_stopping", message = "Stopping"}
        end
        Forma.Log.Info("Welcome to Forma!")
        return {success = true, code = "ok", message = "Greeted"}
    end
}).success)

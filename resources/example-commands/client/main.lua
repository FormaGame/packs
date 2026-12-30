local function ok(message, data)
    return {success = true, code = "ok", message = message, data = data}
end

local result = Forma.Commands.Register("example", {
    description = "Local examples",
    subcommands = {
        greet = {
            description = "Greet someone",
            arguments = {
                {name = "name", type = "string"},
                {name = "tone", type = "enum", choices = {"casual", "formal"},
                 optional = true, default = "casual"}
            },
            execute = function(ctx)
                local prefix = ctx.args.tone == "formal" and "Welcome, " or "Hi, "
                return ok(prefix .. ctx.args.name)
            end
        },
        add = {
            description = "Add two integers",
            arguments = {{name = "a", type = "integer"}, {name = "b", type = "integer"}},
            execute = function(ctx)
                local sum = ctx.args.a + ctx.args.b
                return ok(tostring(sum), {sum = sum})
            end
        },
        echo = {
            description = "Repeat a message",
            arguments = {{name = "message", type = "text"}},
            execute = function(ctx) return ok(ctx.args.message) end
        },
        status = {
            description = "Invoke hello",
            execute = function() return Forma.Commands.Execute("hello", {}) end
        },
        resource = {
            description = "Identify this package",
            execute = function()
                local info = Forma.Resources.GetCurrent()
                return ok(info.id, info)
            end
        }
    }
})
if not result.success then error(result.message) end

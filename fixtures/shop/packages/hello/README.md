# Demo Hello Starter (`demo.hello`)

Local test fixture starter smoke resource (not a published official `forma.*` pack).

- **Command:** `/hello`
- **Expected response:** `success = true`, `code = "ok"`, `message = "Greeted"`
- **Expected log:** `Welcome to Forma!`
- **Lifecycle:** Logs `Hello from demo.hello` on start, unregisters `/hello` and logs `demo.hello stopped cleanly` on stop.

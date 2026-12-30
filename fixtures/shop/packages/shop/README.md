# Demo Shop (`demo.shop`)

Local test fixture quote consumer (not a published official `forma.*` pack).

- **Direct dependency:** `demo.catalog` (`^1.0.0`)
- **Command:** `/quote <sku>` (for example `/quote cap`)
- **Player permission checked:** `demo.shop.view` via `Forma.Permissions.Has`
- **Capabilities:** `commands`, `events.emit`, `events.subscribe`, `exports.call`, `log`, `permissions.check`, `resources`, `timers`
- **Expected output (granted, baseline):**
  - Response: `success = true`, `code = "ok"`, `message = "Quote: cap costs 10"`, `data = { sku = "cap", price = 10, expiresMs = 1000 }`
  - Display log: `Quote displayed: cap costs 10`
  - Expiration log (once after 1000 ms): `Quote expired: cap`
- **Expected output (denied):**
  - Response: `success = false`, `code = "permission_denied"`, `message = "Access denied: missing demo.shop.view"`
- **Cleanup:** Cancels any pending quote timer, removes `quote.ready` event listener, unregisters `/quote`, and logs `Shop stopped` in `OnStop`.

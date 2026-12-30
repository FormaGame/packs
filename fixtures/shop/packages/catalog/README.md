# Demo Catalog (`demo.catalog`)

Local test fixture quote provider (not a published official `forma.*` pack).

- **Export:** `quote(consumer, sku)`
- **Allowed consumer:** `demo.shop` (direct dependency required by runtime)
- **Baseline prices:** `cap = 10`, `boots = 25`
- **Capabilities:** `exports.register`, `log`, `resources`
- **Cleanup:** Unregisters `quote` export and logs `Catalog stopped` in `OnStop`.

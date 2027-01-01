# Local Two-Resource Shop Test Fixture (`demo.catalog` + `demo.shop`)

> **Framework 1.0.0 local test fixture — NOT a published official pack.**
> Official gameplay frameworks (`forma.core`, `forma.economy`, etc.) are not implemented yet. Historical `0.1.0` regression inputs remain frozen under `resources/`, `bundles/`, and `experiences/playground/`. This folder (`fixtures/shop/`) holds the Framework `1.0.0` `demo.*` test experience verified against:
> - CLI `9a7d51006c9116cee258798aea216a5222f86106`
> - SDK `bb54f37f85ad1ab985b7a8fd54aa7c9be1928ed6` (distribution `bb8ca98a30bea2b4b241f271c77630236acbd1c6`, contract fingerprint `988ffbcdd1e26da08e65daed478978c9e800847100c18da7ac03aed13e4504ac`)
> - Reviewed Unreal runtime baseline `73a06c8bd0e6c5cbd504b2062c25f39e6c082c3c`

## Included Resources

All three packages target `runtime = "^1.0.0"` and use **only** WP-01 public APIs available in the first Shipping scope:

1. `demo.hello` (`packages/hello`) — Starter smoke path matching SDK `examples/first-project`. Registers `/hello`.
2. `demo.catalog` (`packages/catalog`) — Independent quote provider. Registers export `quote(consumer, sku)` restricted to consumer `demo.shop` with baseline prices `cap = 10` and `boots = 25`.
3. `demo.shop` (`packages/shop`) — Independent quote consumer declaring direct dependency `"demo.catalog" = "^1.0.0"`. Registers `/quote <sku>` (`/quote cap`, `/quote boots`), checks player permission `demo.shop.view` via `Forma.Permissions.Has`, calls `Forma.Exports.Call("demo.catalog", "quote", sku)`, emits `quote.ready`, logs the quote display, returns the visible price in `FormaResult.message`, and schedules a single 1000 ms one-shot expiration timer (`Forma.Timers.SetTimeout`).

No broken inputs, secrets, production credentials, native shortcuts, or embedded operator policy files exist in these default packages.

## Operator Permissions (Test-Only, Isolated, External)

`demo.shop` requires the player permission `demo.shop.view`. Never hand-edit JSON operator files, never modify normal player permissions, and never store `permissions.json` inside a package or experience directory.

On Windows (pure PowerShell, no Python required):
```powershell
powershell -ExecutionPolicy Bypass -File scripts\shop-test.ps1 -Action setup -WorkDir C:\Work\forma-shop-work -Cli forma.exe
powershell -ExecutionPolicy Bypass -File scripts\shop-test.ps1 -Action grant-permission -WorkDir C:\Work\forma-shop-work
powershell -ExecutionPolicy Bypass -File scripts\shop-test.ps1 -Action revoke-permission -WorkDir C:\Work\forma-shop-work
powershell -ExecutionPolicy Bypass -File scripts\shop-test.ps1 -Action cleanup -WorkDir C:\Work\forma-shop-work
```

Cross-platform Python equivalent:
```sh
python3 scripts/shop_scenarios.py grant-permission --operator-dir /path/to/isolated-operator-dir
python3 scripts/shop_scenarios.py remove-permission --operator-dir /path/to/isolated-operator-dir
```

## Offline Build, Verification & Windows Artifact Packaging

```sh
python3 scripts/shop_scenarios.py verify-all --cli /path/to/forma --sdk /path/to/forma-sdk
python3 scripts/shop_scenarios.py package --cli /path/to/forma --output dist/forma-shop-test-1.0.0 --zip dist/forma-shop-test-1.0.0.zip --overwrite
```

See [expected-messages.json](expected-messages.json) for the exact command responses, logs, and timer counts across every scenario.

# Local Two-Resource Shop Test Fixture (`demo.catalog` + `demo.shop`)

> **Framework 1.0.0 local test fixture — NOT a published official pack.**
> Official declarative deployment recipes (`forma.base`, `forma.empty`, `forma.voting`) live under `recipes/`. Historical `0.1.0` regression inputs remain frozen under `resources/`, `bundles/`, and `experiences/playground/`. This folder (`fixtures/shop/`) holds the Framework `1.0.0` `demo.*` test experience aligned to:
> - SDK 09D `428e49afaa91c4aca8e7aeafe2b2f513f767ea7c` (canonical contract fingerprint `9e61eba9e25d79c743fd0e36f8ee3e64a504a254502be7f50c47404893e93bb5`)
> - CLI 09E `f28eb78fcfc94c678314f47421b70a1e26fc9919` (compatible with 09D SDK fingerprint `9e61eba9e25d79c743fd0e36f8ee3e64a504a254502be7f50c47404893e93bb5`)
> - Reviewed Unreal runtime baseline `0e25df4cab87d5205506eb9292004e5dfbb5f747` (09C acceptance receipt; Shipping binaries built from `23373c38ce2f76f20d30db7be016dd8a7badc47c`)

## Included Resources

All three packages target `runtime = "^1.0.0"` and use **only** WP-01 public APIs available in the first Shipping scope:

1. `demo.hello` (`packages/hello`) — Starter smoke path matching SDK `examples/first-project`. Registers `/hello`.
2. `demo.catalog` (`packages/catalog`) — Independent quote provider. Registers export `quote(consumer, sku)` restricted to consumer `demo.shop` with baseline prices `cap = 10` and `boots = 25`.
3. `demo.shop` (`packages/shop`) — Independent quote consumer declaring direct dependency `"demo.catalog" = "^1.0.0"`. Registers `/quote <sku>` (`/quote cap`, `/quote boots`), checks player permission `demo.shop.view` via `Forma.Permissions.Has`, calls `Forma.Exports.Call("demo.catalog", "quote", sku)`, emits `quote.ready`, logs the quote display, returns the visible price in `FormaResult.message`, and schedules a single 1000 ms one-shot expiration timer (`Forma.Timers.SetTimeout`).

No broken inputs, secrets, production credentials, native shortcuts, or embedded operator policy files exist in these default packages.

## Operator Permissions (Test-Only, Isolated, External)

`demo.shop` requires the player permission `demo.shop.view`. Never hand-edit JSON operator files, never modify normal player permissions, and never store `permissions.json` inside a package or experience directory.

On Windows (pure PowerShell, pass an explicit trusted Framework 1.0.0 `forma.exe` path — never a bare `forma.exe` from global `PATH`):
```powershell
powershell -ExecutionPolicy Bypass -File scripts\shop-test.ps1 -Action setup -WorkDir C:\Work\forma-shop-work -Cli C:\FormaKit\forma.exe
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

# Local Two-Resource Shop Test Fixture (`demo.catalog` + `demo.shop`)

> **Framework 1.0.0 local test fixture — NOT a published official pack.**
> Official gameplay frameworks (`forma.core`, `forma.economy`, etc.) are not implemented yet. Historical `0.1.0` regression inputs remain frozen under `resources/`, `bundles/`, and `experiences/playground/`. This folder (`fixtures/shop/`) holds the Framework `1.0.0` `demo.*` test experience verified against:
> - CLI `6788403f0a14a318185e6a9fd52a57173c48fc45`
> - SDK `c1c645a0a222b8869d3fb54f2cb83b801f85707e` (distribution `0b2f3c309419ea5ead47d8eec51a27ebf7aeb620`, contract fingerprint `ad046f15d70cdcfa1028c1be59e0c8ca17897354c8ab6a79292c47a3414921cc`)
> - Reviewed Unreal runtime baseline `08757854380862f5a2c98fd50dee0f594668a987` (live runtime integration is Prompt 06)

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

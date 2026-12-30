# Local Two-Resource Shop Test Fixture (`demo.catalog` + `demo.shop`)

> **Local test fixture only — NOT a published official pack.**
> Official `forma.*` packs live under `resources/` and `bundles/`. This folder (`fixtures/shop/`) holds `demo.*` local development and verification fixtures for Forma Framework `1.0.0` (SDK commit `0b2f3c309419ea5ead47d8eec51a27ebf7aeb620`, contract fingerprint `ad046f15d70cdcfa1028c1be59e0c8ca17897354c8ab6a79292c47a3414921cc`).

## Included Resources

All three packages target `runtime = "^1.0.0"` and use **only** WP-01 public APIs available in the first Shipping scope:

1. `demo.hello` (`packages/hello`) — Starter smoke path matching SDK `examples/first-project`. Registers `/hello`.
2. `demo.catalog` (`packages/catalog`) — Independent quote provider. Registers export `quote(consumer, sku)` restricted to consumer `demo.shop` with baseline price `cap = 10` (`boots = 25`).
3. `demo.shop` (`packages/shop`) — Independent quote consumer declaring direct dependency `"demo.catalog" = "^1.0.0"`. Registers `/quote <sku>`, checks player permission `demo.shop.view` via `Forma.Permissions.Has`, calls `Forma.Exports.Call("demo.catalog", "quote", sku)`, emits `quote.ready`, logs the quote display, returns the visible price in `FormaResult.message`, and schedules a single 1000 ms one-shot expiration timer (`Forma.Timers.SetTimeout`).

No broken inputs, secrets, native shortcuts, or embedded operator policy files exist in these default packages.

## Operator Permissions (Test-Only, External)

`demo.shop` requires the player permission `demo.shop.view`. Never hand-edit operator files or store `permissions.json` inside a package or experience directory. Use `scripts/shop_scenarios.py` to write schema-validated `permissions.json` into the operator-selected settings root:

```sh
python3 scripts/shop_scenarios.py grant-permission --operator-dir /path/to/operator-settings
python3 scripts/shop_scenarios.py remove-permission --operator-dir /path/to/operator-settings
```

## Offline Build, Verification & Windows Packaging

```sh
python3 scripts/shop_scenarios.py verify-all --cli /path/to/forma --sdk /path/to/forma-sdk
python3 scripts/shop_scenarios.py package --cli /path/to/forma --output dist/05-shop-fixture
```

See [expected-messages.json](expected-messages.json) for the exact command responses, logs, and timer counts across every scenario.

# Forma Packs & Framework 1.0.0 Test Fixtures

This repository separates **Forma Framework 1.0.0 test experiences** from **historical 0.1.0 regression fixtures**. Official gameplay frameworks (`forma.core`, `forma.economy`, etc.) are not implemented yet.

## Pinned Framework 1.0.0 Revisions

- **CLI (`FormaGame/cli`):** `9a7d51006c9116cee258798aea216a5222f86106`
- **SDK (`FormaGame/sdk`):** `bb54f37f85ad1ab985b7a8fd54aa7c9be1928ed6` (distribution `bb8ca98a30bea2b4b241f271c77630236acbd1c6`, canonical contract fingerprint `988ffbcdd1e26da08e65daed478978c9e800847100c18da7ac03aed13e4504ac`)
- **Unreal runtime (`FormaGame/forma`):** `73a06c8bd0e6c5cbd504b2062c25f39e6c082c3c`

## 1. Multiplayer Voting Experience (`fixtures/voting/`)

`fixtures/voting/` provides a server-authoritative multiplayer voting resource (`demo.voting`, `runtime = "^1.0.0"`) built strictly with bindings implemented in `FormaGame/forma` `Docs/RuntimeCoverage.md`:

- **Commands:** `/vote`, `/vote 1`, `/vote 2`, `/vote 3`, `/vote results`, plus operator-only `/vote close` and `/vote reset`.
- **Server Authority & State:** Server owns round progression, eligibility (`Permissions.Has`), private voter records (`scope = "server"`), and public synchronized tallies (`scope = "global"`, `State.CompareAndSet` -> client `State.SubscribeScoped`).
- **Client/Server Split:** `server/marker.lua` (`demo.voting:server-only-marker:08p`) and `server/main.lua` stay strictly inside `full` and `server` `.forma` split archives and never enter `client` archives.
- **Sealed Server Profile:** Includes `server.toml`, `operator/network.json`, `operator/security.json`, `operator/access.json`, and `operator/config/demo.voting/{rules,defaults,server}.json`.

Verify and package locally:
```sh
python3 scripts/voting_fixture.py verify-all --cli /path/to/forma --sdk /path/to/forma-sdk
python3 scripts/voting_fixture.py package --cli /path/to/forma --output dist/forma-voting-test-1.0.0 --zip dist/forma-voting-test-1.0.0.zip --overwrite
lua5.4 tests/voting_behavior.lua
```

See [fixtures/voting/README.md](fixtures/voting/README.md) for the full creator tutorial and Windows dedicated server test procedure.

## 2. Two-Resource Shop Experience (`fixtures/shop/`)

`fixtures/shop/` contains the local standalone/first-Shipping two-resource shop test experience (`demo.hello`, `demo.catalog`, `demo.shop`, `runtime = "^1.0.0"`, WP-01 public APIs only):

- `demo.hello` (`fixtures/shop/packages/hello`) — Starter smoke path (`/hello`).
- `demo.catalog` (`fixtures/shop/packages/catalog`) — Quote provider exporting `quote(consumer, sku)` for `demo.shop` (`cap = 10`, `boots = 25`).
- `demo.shop` (`fixtures/shop/packages/shop`) — Consumer declaring direct dependency `"demo.catalog" = "^1.0.0"`, registering `/quote <sku>`, checking `demo.shop.view`, emitting `quote.ready`, and expiring once after 1000 ms.

Verify and package locally:
```sh
python3 scripts/shop_scenarios.py verify-all --cli /path/to/forma --sdk /path/to/forma-sdk
python3 scripts/shop_scenarios.py package --cli /path/to/forma --output dist/forma-shop-test-1.0.0 --zip dist/forma-shop-test-1.0.0.zip --overwrite
FORMA_CLI=/path/to/forma python3 -m unittest discover -s tests -v
lua5.4 tests/shop_behavior.lua
```

See [fixtures/shop/README.md](fixtures/shop/README.md) and [fixtures/shop/expected-messages.json](fixtures/shop/expected-messages.json).

### Automated Verification vs. Live Unreal Execution

- **Automated fixture verification (this repository & CI):** Validates manifests, runtime ranges, capability declarations, role-separated policies, server profiles (`forma server validate`), split-package isolation, deterministic lockfiles and archives, and simulated Lua behavioral tests (`tests/shop_behavior.lua`, `tests/voting_behavior.lua`).
- **Live Unreal runtime execution:** Simulated Lua tests do not replace real Unreal Engine execution. Run the packaged `forma-shop-test-1.0.0` and `forma-voting-test-1.0.0` artifacts on Windows against the packaged Forma `1.0.0` client and dedicated server (`73a06c8bd0e6c5cbd504b2062c25f39e6c082c3c`).

## 3. Historical 0.1.0 Regression Fixtures (Frozen)

The original provisional `0.1.0` example packages and discovery cases remain frozen as backward-compatibility regression inputs and are **not** Framework `1.0.0` official gameplay packs:

- `resources/hello` (`forma.hello`), `resources/example-commands` (`forma.example-commands`), `resources/example-dependencies` (`forma.example-dependencies`)
- `bundles/examples` (`forma.examples`), `experiences/playground`
- `scripts/fixtures.py` and [fixtures/expected.json](fixtures/expected.json) (23 portable discovery cases)

```sh
python3 scripts/check.py --cli /path/to/forma
python3 scripts/fixtures.py --cli /path/to/forma --check --output /tmp/forma-fixtures
diff -u fixtures/expected.json /tmp/forma-fixtures/expected.json
```

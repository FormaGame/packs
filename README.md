# Forma Packs & Framework 1.0.0 Test Fixtures

This repository separates the **Forma Framework 1.0.0 test experience** from **historical 0.1.0 regression fixtures**. Official gameplay frameworks (`forma.core`, `forma.economy`, etc.) are not implemented yet.

## Pinned Framework 1.0.0 Revisions

- **CLI (`FormaGame/cli`):** `6788403f0a14a318185e6a9fd52a57173c48fc45`
- **SDK (`FormaGame/sdk`):** `c1c645a0a222b8869d3fb54f2cb83b801f85707e` (distribution `0b2f3c309419ea5ead47d8eec51a27ebf7aeb620`, contract fingerprint `ad046f15d70cdcfa1028c1be59e0c8ca17897354c8ab6a79292c47a3414921cc`)
- **Unreal runtime (`FormaGame/forma`):** `08757854380862f5a2c98fd50dee0f594668a987`

## Framework 1.0.0 Experience (`fixtures/shop/`)

`fixtures/shop/` contains the local, distributable two-resource shop test experience (`demo.*` namespace, `runtime = "^1.0.0"`, WP-01 public APIs only):

- `demo.hello` (`fixtures/shop/packages/hello`) — Starter smoke path (`/hello`).
- `demo.catalog` (`fixtures/shop/packages/catalog`) — Independent quote provider exporting `quote(consumer, sku)` for `demo.shop` with baseline prices `cap = 10` and `boots = 25`.
- `demo.shop` (`fixtures/shop/packages/shop`) — Consumer declaring direct dependency `"demo.catalog" = "^1.0.0"`, registering `/quote <sku>` (`/quote cap`, `/quote boots`), checking player permission `demo.shop.view`, emitting `quote.ready`, scheduling a deterministic 1000 ms one-shot expiration timer, and releasing all handles in `OnStop`.

Broken inputs, secrets, production credentials, and operator policy files are never placed inside default packages.

### Automated Verification vs. Live Unreal Runtime Integration

- **Automated fixture verification (this repository & CI):** Validates manifests, runtime ranges, capability declarations, Lua 5.4 syntax, WP-01 contract parity, offline and frozen installation, deterministic lockfiles, resource checksum tamper rejection, split/full archive determinism, PowerShell isolated scenario mutations, and the Lua 5.4 behavioral mock suite (`tests/shop_behavior.lua`).
- **Actual Unreal runtime integration (Prompt 06):** Requires executing the downloadable Windows test distribution (`forma-shop-test-1.0.0`) against the packaged Forma `1.0.0` Windows client (`08757854380862f5a2c98fd50dee0f594668a987`).

Run offline verification and build the Windows test distribution locally:

```sh
python3 scripts/shop_scenarios.py verify-all --cli /path/to/forma --sdk /path/to/forma-sdk
python3 scripts/shop_scenarios.py package --cli /path/to/forma --output dist/forma-shop-test-1.0.0 --zip dist/forma-shop-test-1.0.0.zip --overwrite
FORMA_CLI=/path/to/forma python3 -m unittest discover -s tests -v
lua5.4 tests/shop_behavior.lua
```

### Windows Test Distribution (`forma-shop-test-1.0.0`)

GitHub Actions (`verify-windows` on `windows-2025`) builds, verifies, and uploads the portable artifact **`forma-shop-test-1.0.0`**. It contains:

- `experience/` — Ready-to-test baseline experience (`demo.hello`, `demo.catalog`, `demo.shop`, manifests, deterministic `forma.lock`, installed `resources/`).
- `archives/` — Deterministic full, client, and server `.forma` archives for all three packages.
- `scripts/shop-test.ps1` & `scripts/run_windows_scenarios.ps1` — Pure PowerShell automation for isolated test setup, granting/revoking `demo.shop.view` without manual JSON editing or touching normal player permissions, exercising `cap` `10 -> 12 -> startup-failure -> 14`, rapid edits (`15 -> 16`), dependency removal, and full cleanup.
- `WINDOWS_RUNBOOK.md`, `expected-messages.json`, `provenance.json`, `tests/shop_behavior.lua`, and `checksums.sha256`.

See [fixtures/shop/README.md](fixtures/shop/README.md) and [fixtures/shop/expected-messages.json](fixtures/shop/expected-messages.json) for scenario details.

## Historical 0.1.0 Regression Fixtures (Frozen)

The original provisional `0.1.0` example packages and discovery cases remain frozen as backward-compatibility regression inputs and are **not** Framework `1.0.0` official gameplay packs:

- `resources/hello` (`forma.hello`), `resources/example-commands` (`forma.example-commands`), `resources/example-dependencies` (`forma.example-dependencies`)
- `bundles/examples` (`forma.examples`)
- `experiences/playground`
- `scripts/fixtures.py` and [fixtures/expected.json](fixtures/expected.json) (23 portable discovery cases)

Verify frozen historical fixtures against the pinned CLI on Linux or Windows:

```sh
python3 scripts/check.py --cli /path/to/forma
python3 scripts/fixtures.py --cli /path/to/forma --check --output /tmp/forma-fixtures
diff -u fixtures/expected.json /tmp/forma-fixtures/expected.json
```

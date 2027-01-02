# Forma Packs, Official Recipes & Framework 1.0.0 Experiences

This repository provides **Forma Framework 1.0.0 official deployment recipes**, reference experiences, starter packages, and frozen historical `0.1.0` regression fixtures.

## Authoritative Framework 1.0.0 Revisions (Phase 09I / 09D)

- **SDK (`FormaGame/sdk`):** `428e49afaa91c4aca8e7aeafe2b2f513f767ea7c` (09D canonical contract fingerprint `9e61eba9e25d79c743fd0e36f8ee3e64a504a254502be7f50c47404893e93bb5`)
- **CLI (`FormaGame/cli`):** `8075caae4b563fe430faa8125e1c69f4ba30e1fa` (09B committed baseline; pin the committed 09E CLI revision for 09D fingerprint compatibility)
- **Unreal runtime (`FormaGame/forma`):** `0e25df4cab87d5205506eb9292004e5dfbb5f747` (09C acceptance receipt; Shipping binaries built from `23373c38ce2f76f20d30db7be016dd8a7badc47c`)
- **Manager (`FormaGame/manager`):** `afd0e247a2bf7e1aa0f94364e3723fa8f3ae04a2` (09A/09B baseline; 09G pending)

> **Explicit Tooling Policy (09C P1):** All Python and PowerShell scripts refuse bare `forma` / `forma.exe` names from global `PATH` and verify `--version` reports `forma 1.0.0`. Always pass an explicit trusted Framework 1.0.0 CLI path via `--cli` / `-Cli` or `FORMA_CLI`.

## 1. Official Declarative Deployment Recipes (`recipes/`)

Built strictly against the 09D SDK deployment schemas (`schemas/server/recipe.schema.json`, `schemas/server/settings.schema.json`) and indexed in [recipes/index.json](recipes/index.json) for Manager and CLI provisioning:

- **`forma.base`** (`recipes/forma.base/`) — Minimal private Greybox dedicated server with sensible defaults and zero custom user scripts (`experience = "none"`).
- **`forma.empty`** (`recipes/forma.empty/`, package `packages/forma.empty`) — Minimal supported blank creator deployment with valid client and server Lua entry points.
- **`forma.voting`** (`recipes/forma.voting/`, settings `recipes/forma.voting/settings/demo.voting.settings.json`) — Complete server-authoritative multiplayer voting experience (`demo.voting`) with atomic `State.BatchSet` commits and 8 validated 09D package settings (prompt, options, minimum votes to close, tie-close rule, peer logging, and server-only audit tag — no manual Lua editing required).

Higher-level gameplay ecosystems (roleplay, racing, survival, economy) are documented as future examples only in [recipes/README.md](recipes/README.md); no nonfunctional stub recipes are shipped.

Validate, deploy cleanly, and package offline:
```sh
python3 scripts/recipes.py verify-all --cli /path/to/forma --sdk /path/to/forma-sdk
python3 scripts/recipes.py deploy --recipe forma.voting --output /tmp/forma-profiles/voting --cli /path/to/forma
python3 scripts/recipes.py package --cli /path/to/forma --output dist/forma-recipes-1.0.0 --zip dist/forma-recipes-1.0.0.zip --overwrite
```

## 2. Multiplayer Voting Experience (`fixtures/voting/`)

`fixtures/voting/` holds the reference server-authoritative multiplayer voting resource (`demo.voting`, `runtime = "^1.0.0"`) used by `recipes/forma.voting`:

- **Commands:** `/vote`, `/vote 1`, `/vote 2`, `/vote 3`, `/vote results`, plus operator-only `/vote close` and `/vote reset`.
- **Server Authority & Atomic State:** Server owns round progression, eligibility (`Permissions.Has`), private voter records (`scope = "server"`), and public synchronized tallies (`scope = "global"`), committing mutually dependent updates atomically via `Forma.State.BatchSet` and replicating via `State.SubscribeScoped`.
- **Client/Server Split:** `server/marker.lua` (`demo.voting:server-only-marker:08p`) and `server/main.lua` stay strictly inside `full` and `server` `.forma` split archives and never enter `client` archives.

```sh
python3 scripts/voting_fixture.py verify-all --cli /path/to/forma --sdk /path/to/forma-sdk
python3 scripts/voting_fixture.py package --cli /path/to/forma --output dist/forma-voting-test-1.0.0 --zip dist/forma-voting-test-1.0.0.zip --overwrite
lua5.4 tests/voting_behavior.lua
```

See [fixtures/voting/README.md](fixtures/voting/README.md) and [recipes/README.md](recipes/README.md).

## 3. Two-Resource Shop Experience (`fixtures/shop/`)

`fixtures/shop/` contains the local standalone/first-Shipping two-resource shop test experience (`demo.hello`, `demo.catalog`, `demo.shop`, `runtime = "^1.0.0"`, WP-01 public APIs only):

```sh
python3 scripts/shop_scenarios.py verify-all --cli /path/to/forma --sdk /path/to/forma-sdk
python3 scripts/shop_scenarios.py package --cli /path/to/forma --output dist/forma-shop-test-1.0.0 --zip dist/forma-shop-test-1.0.0.zip --overwrite
FORMA_CLI=/path/to/forma python3 -m unittest discover -s tests -v
lua5.4 tests/shop_behavior.lua
```

See [fixtures/shop/README.md](fixtures/shop/README.md) and [fixtures/shop/expected-messages.json](fixtures/shop/expected-messages.json).

### Automated Verification vs. Live Unreal Execution

- **Automated verification (this repository & CI):** Validates manifests, recipes, settings lowering, runtime ranges, capability declarations, role-separated policies, server profiles (`forma server validate`), split-package isolation, deterministic locks/archives, and simulated Lua behavioral tests (`tests/shop_behavior.lua`, `tests/voting_behavior.lua`).
- **Live Unreal runtime execution:** Simulated Lua tests do not replace real Unreal Engine execution. Run the packaged `forma-recipes-1.0.0`, `forma-voting-test-1.0.0`, and `forma-shop-test-1.0.0` artifacts on Windows against the packaged Forma `1.0.0` client and dedicated server.

## 4. Historical 0.1.0 Regression Fixtures (Frozen)

The original provisional `0.1.0` example packages and discovery cases remain frozen as backward-compatibility regression inputs:

- `resources/hello` (`forma.hello`), `resources/example-commands` (`forma.example-commands`), `resources/example-dependencies` (`forma.example-dependencies`)
- `bundles/examples` (`forma.examples`), `experiences/playground`
- `scripts/fixtures.py` and [fixtures/expected.json](fixtures/expected.json) (23 portable discovery cases)

```sh
python3 scripts/check.py --cli /path/to/forma
python3 scripts/fixtures.py --cli /path/to/forma --check --output /tmp/forma-fixtures
diff -u fixtures/expected.json /tmp/forma-fixtures/expected.json
```

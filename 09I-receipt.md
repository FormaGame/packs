# 09I Receipt — Forma Official Recipes, Package Settings, and 09D Compatibility

- **Status:** `PARTIAL`
  - **PASS (local macOS):** All 09D SDK contract checks (`forma-sdk/scripts/deployment.py`, `forma-sdk/scripts/server.py profile`), Lua 5.4.9 syntax and behavioral suites (`tests/shop_behavior.lua`, `tests/voting_behavior.lua` including 09D settings), Python 3.9.6 & 3.14.11 unit/integration suites (`24/24`), historical fixture regressions (`scripts/check.py`, `scripts/fixtures.py --check`), all three offline verification pipelines (`scripts/shop_scenarios.py verify-all`, `scripts/voting_fixture.py verify-all`, `scripts/recipes.py verify-all`), deterministic double-build checks on all three portable bundles (`forma-recipes-1.0.0`, `forma-voting-test-1.0.0`, `forma-shop-test-1.0.0`), YAML syntax, and PowerShell pure-ASCII/LF checks.
  - **BLOCKED (upstream 09E / 09G):** `FormaGame/cli` `main` is still at 09B (`8075caae4b563fe430faa8125e1c69f4ba30e1fa`, fingerprint `988ffbc...`). Local verification used the read-only local uncommitted 09E-WIP CLI build (`/Users/dan/Documents/Developer/forma-cli/target/release/forma`, `forma 1.0.0`, 09D fingerprint `9e61eba...`). GitHub Actions `FORMA_CLI_REF` cannot yet be pinned to a committed 09E SHA until 09E lands and is pushed; `FormaGame/manager` is at 09A/09B (`afd0e247a2bf7e1aa0f94364e3723fa8f3ae04a2`) pending 09G UI consumption.
  - **PENDING (CI & Windows Unreal):** GitHub Actions `verify-linux` / `verify-windows` once the committed 09E CLI pin lands, native Windows PowerShell execution of updated scripts/tests, and live Windows Unreal Engine packaged dedicated server + 2-client verification.
- **Repository Hygiene:** All changes remain uncommitted in `FormaGame/packs` for review. No sibling repositories (`forma-sdk`, `forma-cli`, `forma-manager`, `forma`) were modified. Nothing was committed, pushed, tagged, or published.

## 1. Authoritative Revisions & Contract Baseline

| Component | Revision / Fingerprint | Notes |
| --- | --- | --- |
| `FormaGame/packs` base `HEAD` | `67742393b0667109573ee61a1b79bfce3b2cad2a` | Target Framework `1.0.0` (uncommitted 09I working tree) |
| `FormaGame/sdk` (09D authoritative) | `428e49afaa91c4aca8e7aeafe2b2f513f767ea7c` | Clean committed 09D baseline |
| Canonical 09D SDK Fingerprint | `9e61eba9e25d79c743fd0e36f8ee3e64a504a254502be7f50c47404893e93bb5` | Sole active Framework `1.0.0` contract fingerprint |
| `FormaGame/cli` (committed `main`) | `8075caae4b563fe430faa8125e1c69f4ba30e1fa` | 09B commit (pre-09D fingerprint `988ffbc...`); **bump `FORMA_CLI_REF` once 09E commits** |
| Local read-only CLI binary used for 09D checks | `forma 1.0.0` (`/Users/dan/Documents/Developer/forma-cli/target/release/forma`) | Local uncommitted 09E-WIP build carrying 09D fingerprint `9e61eba...` |
| `FormaGame/forma` (09C acceptance / Shipping) | `0e25df4cab87d5205506eb9292004e5dfbb5f747` (Shipping `23373c38ce2f76f20d30db7be016dd8a7badc47c`) | Recorded in 09C acceptance receipt |
| `FormaGame/manager` (reference) | `afd0e247a2bf7e1aa0f94364e3723fa8f3ae04a2` | Pre-09G reference |
| Local Verification Runtimes | `Lua 5.4.9`, `Python 3.14.11`, `Python 3.9.6` | macOS (Apple Silicon) |

## 2. 09C Fault Corrections (P1, P2, P3)

1. **P1 — Explicit Trusted CLI Resolution (No Accidental Global `PATH` Execution):**
   - Added `scripts/tooling.py` with `resolve_trusted_cli(...)` and `verify_cli_accepts_sdk(...)`.
   - Every Python verification/packaging script (`scripts/check.py`, `scripts/fixtures.py`, `scripts/shop_scenarios.py`, `scripts/voting_fixture.py`, `scripts/recipes.py`) and every PowerShell automation script (`scripts/shop-test.ps1`, `scripts/run_windows_scenarios.ps1`, `scripts/voting-server-setup.ps1`) refuses bare `forma` / `forma.exe` names from global `PATH`, requires an explicit path (`--cli` / `-Cli`, `FORMA_CLI`, or bundle-local binary), and verifies `<cli> --version` matches `^forma\s+1\.0\.0(?:\s|$)`.
   - Portable bundles include `scripts/tooling.py`, and all docs/generated runbooks (`README.md`, `fixtures/shop/README.md`, `fixtures/voting/README.md`, `WINDOWS_RUNBOOK.md`) specify explicit CLI paths (`C:\FormaKit\forma.exe`).
   - Covered by regressions in `tests/test_recipes.py` (`test_p1_trusted_cli_rejects_bare_names_and_wrong_versions`) and `tests/test_shop_test_ps1.ps1`.
2. **P2 — Updated Repository & Revision References:**
   - Synchronized 09D SDK commit (`428e49a`), canonical 09D fingerprint (`9e61eba...`), Forma 09C commit (`0e25df4` / Shipping `23373c3`), CLI reference (`8075caa` committed + explicit 09E pin requirement), and Manager reference (`afd0e24`) across `scripts/tooling.py`, `scripts/shop_scenarios.py`, `scripts/voting_fixture.py`, `fixtures/shop/expected-messages.json`, `fixtures/voting/expected-messages.json`, `README.md`, `CONTRIBUTING.md`, `fixtures/shop/README.md`, and `fixtures/voting/README.md`.
3. **P3 — CI Pinning & Fail-Closed CLI Compatibility:**
   - Updated `.github/workflows/check.yml` off pre-09B `9a7d510` to `FORMA_SDK_REF=428e49afaa91c4aca8e7aeafe2b2f513f767ea7c` and `FORMA_CLI_REF=8075caae4b563fe430faa8125e1c69f4ba30e1fa`, with an explicit comment documenting that `FORMA_CLI_REF` must be bumped to the committed 09E CLI SHA as soon as 09E is pushed.
   - Preserved fail-closed SDK-linked fingerprint validation (`forma --offline check --sdk <09D-sdk> --json`) so an incompatible 09B CLI is rejected rather than silently allowed.
   - Added `packages/` to `luac5.4`, added `scripts/recipes.py verify-all` + deterministic `forma-recipes-1.0.0` packaging + artifact upload to `.github/workflows/check.yml` and `scripts/ci_windows_standard_user.ps1`.

## 3. Official 09D Packages, Declarative Recipes, and Recipe Index

All recipes conform strictly to `FormaGame/sdk` 09D `schemas/server/recipe.schema.json` and `contract/v1/server/deployment.md` (`source: "local"` with `publisher: "forma.official"`, no unsigned/forged HTTPS `official` origins). Future gameplay ecosystems (roleplay, racing, survival, economy) are **not** included as nonfunctional recipes and are documented as future examples only in `recipes/README.md`.

| Identifier | Kind | Location | Execution Modes | Packages / Startup Order |
| --- | --- | --- | --- | --- |
| `forma.empty` | Official Starter Package | `packages/forma.empty/` | `dedicated`, `private_greybox` | `forma.empty@1.0.0` (`log`, `resources`, `runtime.read`) |
| `demo.voting` | Reference Multiplayer Package | `fixtures/voting/experience/packages/voting/` | `dedicated` | `demo.voting@1.0.0` (15 capabilities, atomic `State.BatchSet`, 09D `Config.Get` settings) |
| `forma.base` | Official 09D Recipe | `recipes/forma.base/recipe.json` | `private_greybox`, `dedicated` | `experience = "none"`, `packages = []`, `start = []` |
| `forma.empty` | Official 09D Recipe | `recipes/forma.empty/recipe.json` | `dedicated`, `private_greybox` | `forma.empty@1.0.0` (`recipes/forma.empty/forma.lock`, `recipes/forma.empty/operator/{network,security,access}.json`) |
| `forma.voting` | Official 09D Recipe | `recipes/forma.voting/recipe.json` | `dedicated` | `demo.voting@1.0.0` (`recipes/forma.voting/forma.lock`, `recipes/forma.voting/settings/demo.voting.settings.json`) |
| Official Recipe Index | Manager-Consumable Catalog | `recipes/index.json` | Catalog (`schema: 1`) | Lists `forma.base`, `forma.empty`, `forma.voting` with `name`, `description`, `version`, `publisher`, `compatibility`, `dependencies`, `installationRequirements`, `configurationFields`, `supportedExecutionModes` |

## 4. 09D Package Settings (`demo.voting`)

Declared in `recipes/forma.voting/settings/demo.voting.settings.json` (`schemas/server/settings.schema.json`), lowered deterministically via 09D `deployment.py` into `fixtures/voting/operator/config/demo.voting/{rules.json, defaults.json, server.json}`, and read at runtime by `fixtures/voting/experience/packages/voting/server/main.lua` via `Forma.Config.Get` with **zero manual Lua editing required**:

| Key | Type | Default | Constraints | Visibility | Apply Mode | Runtime Behavior |
| --- | --- | --- | --- | --- | --- | --- |
| `voting.question` | `string` | `"What should the next activity be?"` | length `4..140` | `replicated` | `reload` | Prompt shown to players and stored in `global:voting.public` |
| `voting.option1` | `string` | `"Street racing"` | length `1..48` | `replicated` | `reload` | Label for choice 1 |
| `voting.option2` | `string` | `"Exploration"` | length `1..48` | `replicated` | `reload` | Label for choice 2 |
| `voting.option3` | `string` | `"Free roam"` | length `1..48` | `replicated` | `reload` | Label for choice 3 |
| `voting.min_votes_to_close` | `int` | `0` | `0..128` | `replicated` | `reload` | Minimum cast votes required before `/vote close` succeeds (`conflict` if below minimum) |
| `voting.allow_tie_close` | `bool` | `true` | boolean | `replicated` | `reload` | When `false`, `/vote close` rejects tied leaders (`conflict`) |
| `voting.announce_peer_events` | `bool` | `true` | boolean | `server` | `reload` | Controls server join/leave peer lifecycle info logs |
| `voting.audit_tag` | `string` | `"voting-v1"` | length `1..32` | `server` | `restart` | Server-only audit tag logged at startup (requires full server restart) |

All 8 invalid setting test cases (`unknownKey`, `nullValue`, `wrongTypeInt`, `belowMinInt`, `aboveMaxInt`, `emptyRequiredString`, `controlCharString`, `boolCoercion`) are verified to fail closed.

## 5. Exact SHA-256 Checksums

### Recipes, Index, Settings, Locks, and Operator Config

| File | SHA-256 |
| --- | --- |
| `recipes/index.json` | `ca342b84c5dae16c652f930afe860d3cabe030297895da4fcc971314b3b28d4e` |
| `recipes/forma.base/recipe.json` | `5198e5568a4ad9f8ee1390cda02b2321677898bfc7a79075fa4dcf38fec0f881` |
| `recipes/forma.empty/recipe.json` | `405c6c2bc040ab8b8175c529049d1bd7429860ff5eea77650e61d445ac520d29` |
| `recipes/forma.empty/forma.lock` | `7297284220f4c6029b90c859a9ce8c0a008f10d94ff4a8e8ab6864c4032bae13` |
| `recipes/forma.voting/recipe.json` | `fc7e037e8d3c2b576a0b5a7ace7fb869e96e64596b9f5a70db2a7be3ab55f578` |
| `recipes/forma.voting/forma.lock` | `7ffeb5c43fff443316615aae5ca6058e6a7203a80bacac4bc6d40a39d2fa147f` |
| `recipes/forma.voting/settings/demo.voting.settings.json` | `c3b87a9214fd9722cb99f9e96cbf6a1e10484bddcd93997cda9ba763313ed797` |
| `fixtures/voting/server.toml` | `a84d10290a653358896c9ee9a0a037695b3cfa6a6b1c0a84bb6b975a11f3215e` |
| `fixtures/voting/operator/config/demo.voting/rules.json` | `db4151d1637d414b786fecad2d6859b455a7d580221408b264f950140cca1a2f` |
| `fixtures/voting/operator/config/demo.voting/defaults.json` | `6624a65d2f59665da79f64c7fd099613a0accb82a6b4b53de706e83b89e0f29f` |
| `fixtures/voting/operator/config/demo.voting/server.json` | `4722e3db565a23fd945f93cd05613842a832c8ec5f9a19a0d3decf05cc6ea31e7` |

### Split Package `.forma` Archives

| Archive | SHA-256 |
| --- | --- |
| `forma.empty-1.0.0.forma` | `2ca95f89eab9f3ff6784bf7693f7e41d7762b20cba45af098200c10a6d3b80d8` |
| `forma.empty-1.0.0-client.forma` | `a21806eb24ce5a646a8e9f4e9b67627be08966764cb39a8f47ce5053846640e8` |
| `forma.empty-1.0.0-server.forma` | `60b827978fbf51516b22bbfef7a91fece129a66d7c1ead23e48e267a628c324c` |
| `demo.voting-1.0.0.forma` | `749d4c5810b451e602a949f891102850498ac9b1b83881a24b1e4001b0ba6160` |
| `demo.voting-1.0.0-client.forma` | `f519f276a2d963775704c700600eafb8e61edcc351d9b2d654bd86776ef0b80d` |
| `demo.voting-1.0.0-server.forma` | `277b6524c1ba3ce170dae1b52d0485ee3092731d2f604176b797eecde41cb9d5` |
| `demo.hello-1.0.0.forma` | `7b5241bfd27b7f98cec0f0e01c2f327e34bfaaba433b7d135c4c201f1cef7583` |
| `demo.catalog-1.0.0.forma` | `71558873784e1315576ded3185c2945028a5a23641e64f4ce158f4d7ca4a2324` |
| `demo.shop-1.0.0.forma` | `f2e532edf1483c6d65e98dcf1f71a7de3d40a59a3213bcd5f629ecb43ed7e03d` |

### Portable Deterministic Distribution Bundles (`dist/`, verified byte-identical across 2 builds)

| Bundle / Manifest | File Count | SHA-256 |
| --- | --- | --- |
| `dist/forma-recipes-1.0.0.zip` | — | `0934b08ac4989956eae1ebb70f23b727b498b83b5fca19092677cd7303660c8c` |
| `dist/forma-recipes-1.0.0/checksums.sha256` | `35` | `3f146f4534e567adab2f47ad98beb708aac95fa3abbe647ab006354c9442c7a9` |
| `dist/forma-voting-test-1.0.0.zip` | — | `8d644d5eff76f82ecdedee3cdb1adf984b059f1d268cb77b7ddf4297f0982546` |
| `dist/forma-voting-test-1.0.0/checksums.sha256` | `29` | `0f2c776c026a7b9241b175e06fded8598a26de543c576b458355bffc13c9f205` |
| `dist/forma-voting-test-1.0.0/voting/experience/forma.lock` | — | `5bac67bd6bfd277ff065d6a5179b6bfdd5357d656c6a5df69d6df32ad257ed39` |
| `dist/forma-shop-test-1.0.0.zip` | — | `dc06751823076db28f5863369b5232e4b2244f3b88da8a620de7cd842b9c07a9` |
| `dist/forma-shop-test-1.0.0/checksums.sha256` | `37` | `d8ef528c00083f0e8dbbc70ac2e350c883cac166d77b9dcf762a84a172112331` |
| `dist/forma-shop-test-1.0.0/experience/forma.lock` | — | `b59489419d34addc2fcee208c89434c8f34b1e368f78505655411ea0862e13d1` |

## 6. Build, Validation & Declarative Deployment Commands

Always supply an explicit path to a trusted Framework `1.0.0` CLI binary (never bare `forma` / `forma.exe` from global `PATH`):

```bash
CLI=/path/to/trusted/forma
SDK=/path/to/forma-sdk

# Lua 5.4 syntax + behavioral suites (Shop + Voting incl. 09D settings)
find resources packages fixtures/shop fixtures/voting tests -name '*.lua' -print0 | xargs -0 -n1 luac -p
lua tests/shop_behavior.lua
lua tests/voting_behavior.lua

# Python unit + CLI integration suite (24 tests)
FORMA_CLI="$CLI" FORMA_SDK="$SDK" python3 -m unittest discover -s tests -v

# Historical fixtures + Shop + Voting + Official 09D Recipes verification
python3 scripts/check.py --cli "$CLI"
python3 scripts/fixtures.py --cli "$CLI" --check
python3 scripts/shop_scenarios.py verify-all --cli "$CLI" --sdk "$SDK"
python3 scripts/voting_fixture.py verify-all --cli "$CLI" --sdk "$SDK"
python3 scripts/recipes.py verify-all --cli "$CLI" --sdk "$SDK"

# Direct 09D SDK reference validation (Python 3.11+ with tomllib)
python3 "$SDK/scripts/deployment.py" recipes/forma.base/recipe.json
python3 "$SDK/scripts/deployment.py" recipes/forma.empty/recipe.json
python3 "$SDK/scripts/deployment.py" recipes/forma.voting/recipe.json \
  --settings recipes/forma.voting/settings/demo.voting.settings.json

# Clean declarative deployment (no manual Lua edits or shell setup required)
python3 scripts/recipes.py deploy --recipe forma.voting \
  --output /tmp/forma-voting \
  --override voting.min_votes_to_close=2 \
  --override voting.allow_tie_close=false \
  --cli "$CLI"

# Deterministic portable offline bundles
python3 scripts/recipes.py package --cli "$CLI" --output dist/forma-recipes-1.0.0 --zip dist/forma-recipes-1.0.0.zip --overwrite
python3 scripts/voting_fixture.py package --cli "$CLI" --output dist/forma-voting-test-1.0.0 --zip dist/forma-voting-test-1.0.0.zip --overwrite
python3 scripts/shop_scenarios.py package --cli "$CLI" --output dist/forma-shop-test-1.0.0 --zip dist/forma-shop-test-1.0.0.zip --overwrite
```

## 7. Verification Results Matrix

| Check | Status | Environment | Details |
| --- | --- | --- | --- |
| `luac -p` across `resources/`, `packages/`, `fixtures/`, `tests/` | `PASS` | Local macOS (`Lua 5.4.9`) | Zero syntax errors |
| `lua tests/shop_behavior.lua` | `PASS` | Local macOS (`Lua 5.4.9`) | All 9 scenarios passed, 0 orphans |
| `lua tests/voting_behavior.lua` | `PASS` | Local macOS (`Lua 5.4.9`) | 11-step + 16 request lifecycle + atomic `State.BatchSet` + 09D settings (`min_votes_to_close`, `allow_tie_close`, `announce_peer_events`, custom prompt/options), 0 orphans |
| `unittest discover -s tests -v` | `PASS` | Local macOS (`Python 3.14.11` & `Python 3.9.6`) | `24/24` tests passed across `test_recipes.py`, `test_shop_scenarios.py`, `test_voting_fixture.py` |
| `scripts/check.py` & `scripts/fixtures.py --check` | `PASS` | Local macOS (09E-WIP CLI) | Historical `0.1.0` `forma.*` packs & 23 portable cases match `fixtures/expected.json` with zero diff |
| `scripts/shop_scenarios.py verify-all` | `PASS` | Local macOS (09D SDK + 09E-WIP CLI) | SDK-linked check (`9e61eba...`), all 6 scenario locks, tamper rejection, contract audit |
| `scripts/voting_fixture.py verify-all` | `PASS` | Local macOS (09D SDK + 09E-WIP CLI) | SDK-linked check, split marker isolation, `server validate --json`, all 4 negative checks |
| `scripts/recipes.py verify-all` | `PASS` | Local macOS (09D SDK + 09E-WIP CLI) | Index integrity, SDK `deployment.py` parity, all 8 invalid settings rejections, clean + repeated deterministic + Unicode/spaced deployments, custom overrides validated by `forma server validate` |
| `forma-sdk/scripts/deployment.py` & `server.py profile` | `PASS` | Local macOS (09D SDK `428e49a`) | Validated all 3 recipes (`Startup order []`, `['forma.empty']`, `['demo.voting']`) |
| Double-build determinism & `checksums.sha256` (all 3 bundles) | `PASS` | Local macOS | `diff -ru` empty, `cmp` byte-identical `.zip`s, all checksums verified, bundle-embedded Lua suites pass |
| `.github/workflows/check.yml` YAML & 5 `.ps1` ASCII/LF checks | `PASS` | Local macOS | Valid YAML; all 5 `.ps1` scripts pure ASCII, no BOM, LF only |
| GitHub Actions `verify-linux` & `verify-windows` | `BLOCKED` | GitHub Actions | Blocked on committed 09E CLI SHA (`FORMA_CLI_REF` currently points at 09B `8075caa` which fails closed against 09D SDK `428e49a`) |
| Native Windows PowerShell execution (`test_shop_test_ps1.ps1`, `ci_windows_standard_user.ps1`) | `PENDING` | Windows | Requires Windows runner / machine after 09E CLI pin lands |
| `FormaGame/manager` 09G recipe catalog & settings UI consumption | `BLOCKED` | Manager (`09G`) | Pending 09G implementation in `FormaGame/manager` |
| Live Windows Unreal Engine dedicated server + 2-client execution | `PENDING` | Windows Unreal (`09C` / `23373c3`) | Simulated Lua tests do not replace real Unreal runtime execution |

## 8. Remaining Integration Requirements

1. **Pin Committed 09E CLI Revision (`FormaGame/cli`):** Once 09E lands on `FormaGame/cli` `main` (carrying 09D fingerprint `9e61eba9e25d79c743fd0e36f8ee3e64a504a254502be7f50c47404893e93bb5` and shared recipe/deployment commands), update `CLI_COMMIT` in `scripts/tooling.py` and `FORMA_CLI_REF` in `.github/workflows/check.yml`, then rerun the full Linux and Windows GitHub Actions workflow.
2. **Adopt Native CLI Recipe Provisioning (Once 09E Exposes It):** `scripts/recipes.py deploy` currently prepares 09D-compliant profiles and delegates final validation to `forma --offline server validate --json`. When 09E exposes native recipe installation/deployment subcommands, add an end-to-end integration test exercising the native CLI command directly against `recipes/index.json` and `recipes/forma.{base,empty,voting}/recipe.json`.
3. **09G Manager UI Integration (`FormaGame/manager`):** Consume `recipes/index.json` and `recipes/forma.voting/settings/demo.voting.settings.json` in Manager's catalog and settings editor, verifying clean deployment and settings updates with reload vs. restart prompts.
4. **Live Windows Unreal Execution:** Run `forma-recipes-1.0.0`, `forma-voting-test-1.0.0`, and `forma-shop-test-1.0.0` on Windows against the packaged Framework `1.0.0` dedicated server and clients using an explicit trusted CLI path.

---

## Addendum — 09E Committed CLI Pin & CI Resolution

- **Resolved Blocker:** GitHub Actions run [`53259926653`](https://github.com/FormaGame/packs/actions/runs/53259926653) (`verify-linux` job `164936371694`, `verify-windows` job `164936371874`) on commit `a4a62b785b20eabbee83f9efeaf2617688956bac` failed closed during `forma --offline sdk install --path .sdk` (`Framework descriptor fingerprint mismatch`) because `FORMA_CLI_REF` still pinned the 09B CLI (`8075caae4b563fe430faa8125e1c69f4ba30e1fa`) while `FORMA_SDK_REF` pinned the 09D SDK (`428e49afaa91c4aca8e7aeafe2b2f513f767ea7c`).
- **Updated Pinned Revisions:**
  - `FormaGame/cli` (`FORMA_CLI_REF` / `CLI_COMMIT`): updated from `8075caae4b563fe430faa8125e1c69f4ba30e1fa` (09B) to **`f28eb78fcfc94c678314f47421b70a1e26fc9919`** (09E committed CLI, CI passing).
  - `FormaGame/sdk` (`FORMA_SDK_REF` / `SDK_COMMIT`): preserved at **`428e49afaa91c4aca8e7aeafe2b2f513f767ea7c`** (09D).
  - Canonical Framework `1.0.0` contract fingerprint: preserved at **`9e61eba9e25d79c743fd0e36f8ee3e64a504a254502be7f50c47404893e93bb5`** (no fallback or downgrade).
- **Files Updated:**
  - `.github/workflows/check.yml` (`FORMA_CLI_REF` and workflow comment)
  - `scripts/tooling.py` (`CLI_COMMIT`)
  - `tests/test_shop_scenarios.py` (assert pinned 09E CLI SHA and forbid 09B `8075caa`)
  - `fixtures/shop/expected-messages.json`, `fixtures/voting/expected-messages.json` (`cliCommit`)
  - `README.md`, `fixtures/shop/README.md`, `fixtures/voting/README.md` (active CLI pin docs)
  - `scripts/voting_fixture.py`, `scripts/recipes.py`, `tests/test_recipes.py` (Windows ACL pre-check `verify_windows_profile_permissions(..., has_experience=False)` support for `experience = "none"` recipes such as `forma.base`, plus unit regression coverage after Windows run `53266079121`)
  - `09I-receipt.md` (this addendum; sections 1–8 preserved as historical evidence)
- **Local Verification (Clean Committed 09E CLI `f28eb78` Built with `cargo build --locked --offline`):**
  - `PASS`: `forma --version` (`forma 1.0.0`), `forma --offline doctor --json` (`fingerprint 9e61eba9e25d79c743fd0e36f8ee3e64a504a254502be7f50c47404893e93bb5`)
  - `PASS`: `luac -p`, `lua tests/shop_behavior.lua` (9 scenarios, 0 orphans), `lua tests/voting_behavior.lua` (11-step + 16 lifecycle + atomic `State.BatchSet` + 09D settings, 0 orphans)
  - `PASS`: `scripts/check.py --cli <09E-cli>` & `scripts/fixtures.py --cli <09E-cli> --check` (23 portable cases, zero diff vs `fixtures/expected.json`)
  - `PASS`: `scripts/shop_scenarios.py verify-all --cli <09E-cli> --sdk <09D-sdk>` (offline SDK install + linked check + tamper rejection)
  - `PASS`: `scripts/voting_fixture.py verify-all --cli <09E-cli> --sdk <09D-sdk>` (offline SDK install + split isolation + `server validate` + all 4 negative checks)
  - `PASS`: `scripts/recipes.py verify-all --cli <09E-cli> --sdk <09D-sdk>` (all 3 recipes, 8 negative settings, clean + repeated + Unicode/spaced + custom override deployments)
  - `PASS`: `FORMA_CLI=<09E-cli> FORMA_SDK=<09D-sdk> python3 -m unittest discover -s tests -v` (`25/25` passed)
  - `PASS`: Double-build deterministic bundle verification (`diff -ru` + `cmp`) with committed 09E CLI `f28eb78`:
    - `forma-shop-test-1.0.0.zip`: `00c260da9756c7b3a651c05ecb866d54fa4d23a059f6c0fc3cf37b4531ac85c1`
    - `forma-voting-test-1.0.0.zip`: `1a845eb939a0c66d721be597188c555211986b6d75312308bdd6ad7a056516f5`
    - `forma-recipes-1.0.0.zip`: `c74986d93027d631e976a377ff03b214bc07df42ea3bc6324b3e0bf71ebf81df`
- **Remaining Limitations:**
  - `FormaGame/manager` 09G recipe catalog & settings UI consumption remains pending downstream Manager adoption.
  - Real Windows Unreal Engine packaged dedicated server + two-client execution against matching 09D Shipping binaries remains pending independent Windows Unreal runtime testing (simulated Lua tests do not substitute for Unreal execution).
  - Production recipe/artifact signing trust roots and hosted delivery remain out of scope for local 09I/09E offline artifacts.

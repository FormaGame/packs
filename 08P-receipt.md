# 08P Receipt — Forma Multiplayer Voting Experience

- **Status:** `PARTIAL`
  - All independent offline Mac verification passes: SDK contract arity/role checks, `forma-sdk/scripts/server.py profile`, `forma --offline server validate --json`, deterministic CLI split-package isolation, negative security/tamper/dependency checks, 17 Python unit & CLI integration tests, Shop fixture reconciliation, and historical `forma.*` fixture compatibility.
  - Standalone Lua 5.4 runtime execution (`lua5.4 tests/voting_behavior.lua`) is wired into Linux CI (not installed locally on this Mac; syntax-checked locally via the CLI's built-in Lua 5.4 parser).
  - Real Unreal Engine packaged dedicated-server multiplayer execution (two-player 11-step scenario) requires Windows runtime execution and is intentionally distinguished from simulated Lua tests.
  - **Not published, pushed, or tagged. Not an official `forma.*` pack and not authorization to release.**

## Baseline Revisions & Environment

| Component | Revision / Value |
| --- | --- |
| `FormaGame/packs` base `HEAD` | `7ee110885e7068f84d76c2f3d4bf222eda8c25f7` (uncommitted working tree) |
| Tracked-file `git diff --binary` SHA-256 | `7c362e9143e37e0d380fa42cc00fe035b8b4c828e7a8e475a99b636c471ceb7f` |
| `FormaGame/sdk` (read-only) | `bb54f37f85ad1ab985b7a8fd54aa7c9be1928ed6` (distribution `bb8ca98a30bea2b4b241f271c77630236acbd1c6`) |
| Canonical SDK 1.0.0 Fingerprint | `988ffbcdd1e26da08e65daed478978c9e800847100c18da7ac03aed13e4504ac` |
| `FormaGame/cli` (read-only) | `9a7d51006c9116cee258798aea216a5222f86106` (`/Users/dan/Documents/Developer/forma-cli/target/release/forma`) |
| `FormaGame/forma` runtime reference (read-only) | `73a06c8bd0e6c5cbd504b2062c25f39e6c082c3c` |
| Verification host | macOS (`python3` 3.9.6, `/opt/homebrew/bin/python3.14` 3.14.11; no local `lua5.4` or `pwsh`) |

## Resource Identifiers

- **New multiplayer voting fixture (`fixtures/voting/`):**
  - `demo.voting` (`1.0.0`, `runtime = "^1.0.0"`, server profile `voting`)
  - Harmless server-only split marker: `demo.voting:server-only-marker:08p` (`server/marker.lua`, verified absent from `demo.voting-1.0.0-client.forma`)
- **Reconciled Shop fixtures (`fixtures/shop/`):**
  - `demo.hello` (`1.0.0`)
  - `demo.catalog` (`1.0.0`)
  - `demo.shop` (`1.0.0`)
- **Preserved historical examples (`resources/`, `bundles/`, `experiences/playground/`, `fixtures/expected.json`):**
  - `forma.hello`, `forma.example-commands`, `forma.example-dependencies`, `forma.examples` (unchanged, verified against CLI `9a7d510`)

## Supported SDK APIs Used (`demo.voting`)

Every call below is verified against both `FormaGame/sdk` (`contract/v1/foundation.json` existence, arity, and role environments) and `FormaGame/forma` (`Docs/RuntimeCoverage.md` implemented 125-function surface):

- **Shared (`shared/config.lua`):** `0` `Forma.*` calls (pure Lua configuration, route constants, validation, and formatting helpers).
- **Client (`client/main.lua` — 14 APIs, 9 capabilities: `commands`, `log`, `native.observe`, `network.client`, `resources`, `session.read`, `state.read`, `subscriptions.remove`, `tasks`):**
  - `Forma.Commands.Register`, `Forma.Commands.Unregister`
  - `Forma.Log.Info`, `Forma.Log.Warn`
  - `Forma.NativeEvents.Subscribe`
  - `Forma.Network.Request`
  - `Forma.Resources.OnStart`, `Forma.Resources.OnStop`
  - `Forma.Session.Get`, `Forma.Session.OnChange`
  - `Forma.State.GetScoped`, `Forma.State.SubscribeScoped`
  - `Forma.Subscriptions.Unsubscribe`
  - `Forma.Tasks.Cancel`
- **Server (`server/main.lua` — 14 APIs, 11 capabilities: `config.read`, `log`, `network.receive`, `permissions.check`, `resources`, `runtime.read`, `server.read`, `session.read`, `state.read`, `state.write`, `subscriptions.remove`):**
  - `Forma.Config.Get`
  - `Forma.Log.Info`, `Forma.Log.Warn`
  - `Forma.Network.On`
  - `Forma.Permissions.Has`
  - `Forma.Resources.OnStart`, `Forma.Resources.OnStop`
  - `Forma.Runtime.GetInfo`
  - `Forma.Server.OnConnection`
  - `Forma.Session.Get`
  - `Forma.State.CompareAndSet`, `Forma.State.GetScoped`, `Forma.State.SetScoped`
  - `Forma.Subscriptions.Unsubscribe`
- **Role isolation enforced by `fixtures/voting/operator/security.json`:**
  - Client/standalone is **not** granted `state.write`, `network.receive`, `permissions.check`, `server.read`, or `config.read`.
  - Server is **not** granted `commands`, `network.client`, `native.observe`, or `tasks`.
  - `operator/access.json` grants `voting.vote` to `everyone` and **never** grants `voting.admin` to `everyone`.

## Build & Validation Commands

```sh
# 1. Voting fixture static audit, split-package verification, server validate, negative tamper/dependency checks
python3 scripts/voting_fixture.py verify-all \
  --cli /Users/dan/Documents/Developer/forma-cli/target/release/forma \
  --sdk /Users/dan/Documents/Developer/forma-sdk

# 2. Deterministic portable voting bundle & zip (verified byte-identical across independent builds)
python3 scripts/voting_fixture.py package \
  --cli /Users/dan/Documents/Developer/forma-cli/target/release/forma \
  --output dist/forma-voting-test-1.0.0 \
  --zip dist/forma-voting-test-1.0.0.zip \
  --overwrite

# 3. Reconciled Shop fixture verification & portable bundle
python3 scripts/shop_scenarios.py verify-all \
  --cli /Users/dan/Documents/Developer/forma-cli/target/release/forma \
  --sdk /Users/dan/Documents/Developer/forma-sdk

python3 scripts/shop_scenarios.py package \
  --cli /Users/dan/Documents/Developer/forma-cli/target/release/forma \
  --output dist/forma-shop-test-1.0.0 \
  --zip dist/forma-shop-test-1.0.0.zip \
  --overwrite

# 4. Unit & CLI integration tests (17 tests)
FORMA_CLI=/Users/dan/Documents/Developer/forma-cli/target/release/forma \
  python3 -m unittest discover -s tests -v

# 5. Historical repository checks & frozen fixtures/expected.json diff
python3 scripts/check.py --cli /Users/dan/Documents/Developer/forma-cli/target/release/forma
python3 scripts/fixtures.py --cli /Users/dan/Documents/Developer/forma-cli/target/release/forma --check --output dist/_vf
diff -u fixtures/expected.json dist/_vf/expected.json
```

## Artifact & Package SHA-256 Hashes

| Artifact / File | SHA-256 |
| --- | --- |
| `dist/forma-voting-test-1.0.0.zip` | `a51c3760e62602a5249672719f673a1a0dd44edcddc4cf7cdd09bdfd39412fbb` |
| `dist/forma-voting-test-1.0.0/checksums.sha256` (28 files) | `dd99b0ebc13832691ba93b8cb8f66667a05c2c49535e93f76dced11ade29d176` |
| `dist/forma-voting-test-1.0.0/voting/server.toml` | `e46628bdd46606aab3499f8799cd82e1ba68aa99c0cbc130df0e7d341400ff39` |
| `dist/forma-voting-test-1.0.0/voting/experience/forma.lock` | `78c391b697deac3151573fc937b73ffc2d58c2017baac8309efbe4ede1f938d5` |
| `dist/forma-voting-test-1.0.0/archives/demo.voting-1.0.0.forma` | `d4328a3dc20f2ef2ad6d285fed8ef5281e85619c0681ce3197d9f70d463c2901` |
| `dist/forma-voting-test-1.0.0/archives/demo.voting-1.0.0-client.forma` | `ec15460a2c78431d405655f8aec855fe5db65983df01edab516a7c1da43d73a6` |
| `dist/forma-voting-test-1.0.0/archives/demo.voting-1.0.0-server.forma` | `450b64540d5bd4d65c53b5f5fb851b83fa3bf86a22944a3f85a09eb478a12725` |
| `dist/forma-shop-test-1.0.0.zip` | `a80e1649811308587d8a2945ae1b4c476880cb7ffa6a10d3da6bd472b95073f0` |
| `dist/forma-shop-test-1.0.0/checksums.sha256` (36 files) | `ea5d0173d77927137cbe93af5828516de995323a15deded29ea8f717200563f5` |
| `dist/forma-shop-test-1.0.0/experience/forma.lock` | `b59489419d34addc2fcee208c89434c8f34b1e368f78505655411ea0862e13d1` |

### Split Archive Partitioning (`demo.voting`)

- **Client archive (`demo.voting-1.0.0-client.forma`):** `client/main.lua`, `package.toml`, `shared/config.lua` (`server/main.lua`, `server/marker.lua`, and `demo.voting:server-only-marker:08p` verified absent).
- **Server archive (`demo.voting-1.0.0-server.forma`):** `package.toml`, `server/main.lua`, `server/marker.lua`, `shared/config.lua`.
- **Full archive (`demo.voting-1.0.0.forma`):** `client/main.lua`, `package.toml`, `server/main.lua`, `server/marker.lua`, `shared/config.lua`.

## Test Results

| Check | Status | Notes |
| --- | --- | --- |
| `scripts/voting_fixture.py verify-all` (with pinned CLI + SDK) | **PASS** | SDK-linked `forma check`, split isolation, `forma server validate --json`, relocated `--frozen`, tampered network/checksum & missing dependency negative cases, Lua 5.4 syntax check of `tests/voting_behavior.lua` |
| `forma-sdk/scripts/server.py profile` on packaged `voting/` | **PASS** | `Startup order ['demo.voting']` (verified with owner-only `0700`/`0600` permissions) |
| `forma --offline server validate --json` on packaged `voting/` | **PASS** | `{"ok":true,"valid":true,"profile":"voting","order":["demo.voting"],"fingerprint":"988ffbcdd1e26da08e65daed478978c9e800847100c18da7ac03aed13e4504ac"}` |
| `forma-sdk/scripts/contract.py` (`references` + arity + role) on all voting & shop `.lua` | **PASS** | 14 client + 14 server + 0 shared/marker calls in `demo.voting`; 5 + 5 + 12 calls in `demo.hello`/`demo.catalog`/`demo.shop` |
| Deterministic build & `checksums.sha256` verification (`voting` & `shop`) | **PASS** | Byte-identical directory trees and `.zip` archives across independent builds |
| `python3 -m unittest discover -s tests -v` | **PASS** | 17/17 passed (`test_shop_scenarios.py` + `test_voting_fixture.py`) |
| `scripts/shop_scenarios.py verify-all` (reconciled to `988ffbc...`) | **PASS** | All shop scenarios, negative tamper rejection, and deterministic locks verified |
| `scripts/check.py` & `scripts/fixtures.py --check` (`fixtures/expected.json`) | **PASS** | 23 portable historical cases match `fixtures/expected.json` with zero diff |
| `.github/workflows/check.yml` YAML & PowerShell pure-ASCII LF check | **PASS** | Valid YAML; all 4 `.ps1` scripts pure ASCII, no BOM, LF-only |
| `lua5.4 tests/voting_behavior.lua` (multi-VM Lua simulation) | **UNVERIFIED LOCALLY (CI)** | `lua5.4` is not installed on this Mac; syntax checked via CLI `mlua`, executed in Linux GitHub Actions (`verify-linux`) |
| `scripts/voting-server-setup.ps1` Windows ACL setup | **UNVERIFIED LOCALLY (Windows)** | `pwsh`/`icacls` not available on macOS; pure-ASCII/LF and leaf-name guard checked in unit tests |
| Real Unreal packaged dedicated server + 2 clients (11-step scenario) | **REMAINING (Windows)** | Requires Windows packaged dedicated server + two Forma clients; see section below |

## Remaining Unreal Verification (Windows)

Use the portable bundle `dist/forma-voting-test-1.0.0.zip` (or GitHub Actions artifact `forma-voting-test-1.0.0`) and follow `dist/forma-voting-test-1.0.0/WINDOWS_RUNBOOK.md` (and `fixtures/voting/README.md`):

1. Verify `checksums.sha256` in the extracted bundle.
2. Prepare a private, owner-only profile folder whose leaf name is `voting` (matching `profile = "voting"` in `server.toml`):
   ```powershell
   powershell -ExecutionPolicy Bypass -File scripts\voting-server-setup.ps1 -Action setup -ProfileDir C:\FormaTest\voting -Cli forma.exe
   ```
3. Optionally grant `voting.admin` to the test operator UUID (`grant-admin` updates `operator\access.json` and re-seals `server.toml` atomically):
   ```powershell
   powershell -ExecutionPolicy Bypass -File scripts\voting-server-setup.ps1 -Action grant-admin -ProfileDir C:\FormaTest\voting -AdminPlayerId 00000000-0000-4000-8000-000000000001 -Cli forma.exe
   ```
4. Inside `C:\FormaTest\voting`, validate offline (`forma.exe --offline server validate --json`), install/activate the approved packaged dedicated server build (`forma.exe --offline server install --artifact ...`), and run `forma.exe server start`.
5. Launch two packaged Forma clients with separate `-FormaSaved` directories and `-FormaExperience=C:\FormaTest\voting\experience`, join `127.0.0.1:7777`, and verify all 11 steps plus negative checks against `fixtures/voting/expected-messages.json`.
6. Stop cleanly (`forma.exe server stop` from `C:\FormaTest\voting`) and clean up via `voting-server-setup.ps1 -Action cleanup -ProfileDir C:\FormaTest\voting -RemoveProfileDir`.

## Known SDK & Runtime Limitations Documented

1. **Development player identity (pending 08G):** `context.sender` comes from local development admission (`data/players.json`) rather than verified account identity. Duplicate-vote enforcement prevents repeat votes from the same admitted player ID within a round (including across disconnect/reconnect), but does **not** provide permanent account-level sybil protection until 08G lands.
2. **Ephemeral memory state (`storage.mode = "memory"`):** `global:voting.public` and `server:voting.private` reset to Round 1 (`open`, `Total: 0`) on a full resource restart or server restart; no unsupported persistence API is used.
3. **Reload restriction with connected players:** Native Unreal refuses live resource reload while players are connected (`restart_required`). `demo.voting` respects this restriction and provides clean `OnStop` teardown (`Commands.Unregister`, `Tasks.Cancel`, `Subscriptions.Unsubscribe`) for empty-server reload or full restart without accumulating duplicate handlers.
4. **Manual client experience staging (pending 08H):** Clients currently launch with `-FormaExperience=C:\FormaTest\voting\experience` until automatic split client archive download lands in 08H. `demo.voting-1.0.0-client.forma` is already split, inspected, and verified free of server scripts and `demo.voting:server-only-marker:08p` in preparation for 08H.
5. **Profile directory naming & permissions:** Both `forma-sdk/scripts/server.py` and `forma server validate` require the profile folder's leaf directory name to match `server.toml`'s `profile = "voting"` and require owner-only permissions (`chmod 700/600` on POSIX, `icacls` owner-only ACLs on Windows).

---

## Prompt 08P Correction — Voting Request Lifecycle & Cross-Platform CI

- **Original failed commit:** `7bff603448344bdd55241b1baee182df1ae3844a`
- **Original failed GitHub Actions run:** `https://github.com/FormaGame/packs/actions/runs/53106168011`
  - Linux job (`164449726050`): `lua5.4: tests/voting_behavior.lua:527: assertion failed!`
  - Windows job (`164449725729`): `forma --offline server validate --json` returned `{"code":"server_error","error":"run forma dev without elevation","ok":false,"schema":1}`
- **Pinned baseline (unchanged):**
  - `FormaGame/sdk`: `bb54f37f85ad1ab985b7a8fd54aa7c9be1928ed6` (distribution `bb8ca98a30bea2b4b241f271c77630236acbd1c6`)
  - Canonical contract fingerprint: `988ffbcdd1e26da08e65daed478978c9e800847100c18da7ac03aed13e4504ac`
  - `FormaGame/cli`: `9a7d51006c9116cee258798aea216a5222f86106`
  - Local Lua runtime used for behavioral execution: `Lua 5.4.9` (`/opt/homebrew/opt/lua@5.4/bin/lua`)

### Root Causes

1. **P1 (Linux — Voting client request lifecycle):** In `fixtures/voting/experience/packages/voting/client/main.lua` (`submitRequest`), `inFlightTask = req.data` ran unconditionally *after* `Forma.Network.Request(...)` returned. When `Forma.Network.Request` invoked its completion callback synchronously before returning, the callback cleared `inFlightTask = nil`, and then `inFlightTask = req.data` restored the already-completed handle, blocking every subsequent request from that client with `conflict`. In addition, `handleVoteCommand` checked `readPublicState()` before `isMultiplayerConnected()`, reporting `unavailable` instead of `disconnected` after session drop cleared the local cache.
2. **P2 (Windows — Elevated CI execution & ACL/negative validation gaps):**
   - GitHub-hosted `windows-2025` runs steps elevated as `runneradmin`. The CLI's `Profile::open_private` calls `platform::private` -> `operator_sid()` -> `Identity::current()` (`src/developer/session/windows.rs`), which intentionally enforces `TokenElevation == 0` (`"run forma dev without elevation"`) and verifies owner-only SID DACLs (`verify_acl`).
   - `scripts/voting_fixture.py`'s `enforce_private_permissions()` only applied `chmod` on POSIX and was a no-op on Windows (`os.name == "nt"`).
   - `scripts/voting_fixture.py`'s negative `server validate` test staged the tampered profile under `bad-net` instead of `voting` and only asserted `ok is False`, allowing unrelated directory-name, ACL, or elevation errors to satisfy the negative assertion.

### Files Changed & Implemented Corrections

- `fixtures/voting/experience/packages/voting/client/main.lua`:
  - Added monotonic `nextRequestId`, `activeRequestId`, and per-request `settled` tracking alongside `inFlightTask`.
  - Only retains `inFlightTask = req.data` when `not settled and activeRequestId == requestId` and `running` is true (if `OnStop` occurred re-entrantly, cancels `req.data`).
  - Ignores duplicate, cancelled, stale/superseded, and post-shutdown callbacks (`if settled or activeRequestId ~= requestId then return end` and `if not running then return end`).
  - Clears `activeRequestId` and `inFlightTask` *before* calling `Forma.Tasks.Cancel(handle)` in `clearPendingTask()`.
  - Checks `isMultiplayerConnected()` before `readPublicState()` for `/vote <option>`, `/vote close`, and `/vote reset`.
- `fixtures/voting/server.toml`: Re-sealed `lockSha256` to `a25e175bff518730213dd1d449f9646160a272e5367014e33fb452c0becc3579` for the updated `client/main.lua`.
- `tests/voting_behavior.lua`:
  - Added fallback lookup for packaged `voting/experience/packages/voting/` alongside repo `fixtures/voting/...`.
  - Added 16 explicit request-lifecycle regression cases covering: (1) immediate success, (2) immediate server rejection, (3) immediate transport rejection, (4) sequential requests from the same player, (5) pending async request, (6) duplicate submission while pending, (7) deferred completion, (8) deferred rejection, (9) timeout + recovery, (10) cancellation + recovery, (11) disconnect during pending request, (12) reconnect following cancellation, (13) `OnStop` shutdown during pending request, (14) late callback after shutdown, (15) late callback from older cancelled/timed-out request after a newer request started, and (16) zero orphaned tasks/subscriptions/commands/routes.
- `scripts/voting_fixture.py`:
  - Added Windows SID-based owner-only ACL enforcement (`whoami /user /fo csv /nh` + `icacls <dir> /inheritance:r /grant:r *<SID>:(OI)(CI)F /T /Q`) to `enforce_private_permissions()`.
  - Added `assert_server_validate_rejection()` to assert exact `code == "invalid_profile"`, expected diagnostic substrings, and absence of unrelated elevation/ACL errors.
  - Fixed negative test profile paths to use leaf directory `voting` (`neg-tampered-net/voting` for digest mismatch and `neg-invalid-route/voting` for a re-sealed profile with reserved field `sender` in `operator/network.json`), and checked `demo.missing` on missing-dependency failure.
  - Added `voting/server.toml` discovery to `find_voting_source()`.
- `scripts/voting-server-setup.ps1`:
  - Switched `Set-PrivateAcl` to exact SID syntax (`*${sid}:(OI)(CI)F`) and added `Invoke-ServerValidate` checking exit code plus JSON `ok == true` and `valid == true`.
- `scripts/ci_windows_standard_user.ps1`:
  - New pure-ASCII LF runner that asserts non-elevated execution (`IsInRole(Administrator) == false`) and runs `shop_scenarios.py verify-all`, `voting_fixture.py verify-all`, `python -m unittest discover -s tests -v`, and `voting-server-setup.ps1` (`setup`, `grant-admin`, `revoke-admin`, `cleanup`) with isolated `TEMP`, `TMP`, and `FORMA_DATA_DIR`.
- `.github/workflows/check.yml`:
  - Updated `verify-windows` to create a temporary standard local Windows user (`New-LocalUser` + Built-in Users `S-1-5-32-545`, matching `FormaGame/cli`'s established pattern), execute `scripts/ci_windows_standard_user.ps1` via `Start-Process -Credential $cred -LoadUserProfile`, capture and print stdout/stderr, propagate exit codes, and clean up the temporary directory and user in `finally`, while preserving Windows deterministic packaging, `shop-test.ps1`, `test_shop_test_ps1.ps1`, and both artifact uploads.
- `tests/test_voting_fixture.py`:
  - Added unit tests for `assert_server_validate_rejection` (proving elevation/ACL errors cannot satisfy negative checks), mocked Windows `enforce_private_permissions` (`whoami` + `icacls` SID args), `scripts/ci_windows_standard_user.ps1` pure-ASCII LF/guards, and `invalidNetworkRouteRejected`.

### Updated Artifact & Package SHA-256 Digests

| Artifact / File | SHA-256 |
| --- | --- |
| `dist/forma-voting-test-1.0.0.zip` | `f5183f241191277625f6dae1aa722d60f2728256d360ad52265bced4827ae767` |
| `dist/forma-voting-test-1.0.0/checksums.sha256` (28 files) | `7d8780c09e9fd598636885d37d50fc34fc11340a2d5a89e9b0ba447dece422de` |
| `dist/forma-voting-test-1.0.0/voting/server.toml` | `1dbebc92ae1d747e776de87fae7c7a9784923769345bff4b5bf0fb1692d6ce94` |
| `dist/forma-voting-test-1.0.0/voting/experience/forma.lock` | `a25e175bff518730213dd1d449f9646160a272e5367014e33fb452c0becc3579` |
| `dist/forma-voting-test-1.0.0/archives/demo.voting-1.0.0.forma` | `55884713ba4b9eaea890f96569d4eba2e611173861a44062bd093325258b7af7` |
| `dist/forma-voting-test-1.0.0/archives/demo.voting-1.0.0-client.forma` | `f519f276a2d963775704c700600eafb8e61edcc351d9b2d654bd86776ef0b80d` |
| `dist/forma-voting-test-1.0.0/archives/demo.voting-1.0.0-server.forma` | `450b64540d5bd4d65c53b5f5fb851b83fa3bf86a22944a3f85a09eb478a12725` |
| `dist/forma-shop-test-1.0.0.zip` | `a80e1649811308587d8a2945ae1b4c476880cb7ffa6a10d3da6bd472b95073f0` |
| `dist/forma-shop-test-1.0.0/checksums.sha256` (36 files) | `ea5d0173d77927137cbe93af5828516de995323a15deded29ea8f717200563f5` |
| `dist/forma-shop-test-1.0.0/experience/forma.lock` | `b59489419d34addc2fcee208c89434c8f34b1e368f78505655411ea0862e13d1` |

### Post-Correction Verification Matrix

| Verification Item | Status | Evidence / Notes |
| --- | --- | --- |
| `luac -p` across all `.lua` files (`Lua 5.4.9`) | `PASS` | 0 syntax errors |
| `lua tests/shop_behavior.lua` (`Lua 5.4.9`, repo & packaged bundle) | `PASS` | All 9 scenarios passed, 0 orphans |
| `lua tests/voting_behavior.lua` (`Lua 5.4.9`, repo & packaged bundle) | `PASS` | 11-step scenario + 16 request lifecycle regressions + edge cases passed, 0 orphans |
| `FORMA_CLI=$CLI python3 -m unittest discover -s tests -v` | `PASS` | 19/19 passed (`test_shop_scenarios.py` + `test_voting_fixture.py`) |
| `python3 scripts/check.py --cli $CLI` | `PASS` | All 4 historical `forma.*` packages verified |
| `python3 scripts/fixtures.py --cli $CLI --check` (+ determinism diff) | `PASS` | 23 portable cases match `fixtures/expected.json` identically across two copies |
| `python3 scripts/shop_scenarios.py verify-all --cli $CLI --sdk $SDK` | `PASS` | All scenarios, negative tamper rejection, and locks verified |
| `python3 scripts/voting_fixture.py verify-all --cli $CLI --sdk $SDK` | `PASS` | Positive `server validate`, tampered digest negative, invalid sealed route negative, tampered checksum negative, missing dependency negative, split marker exclusion all verified |
| `forma-sdk/scripts/server.py profile` & `forma --offline server validate --json` on packaged `voting/` | `PASS` | `Startup order ['demo.voting']`, `valid=true`, canonical fingerprint verified |
| `forma-sdk/scripts/contract.py` (`references` + arity + role) on all voting & shop `.lua` | `PASS` | 14 client + 14 server + 0 shared/marker voting calls; 5 + 5 + 12 shop calls verified |
| Double-build determinism & `checksums.sha256` (`forma-voting-test-1.0.0` & `forma-shop-test-1.0.0`) | `PASS` | Byte-identical directory trees and `.zip` archives; client archive verified free of server files and `demo.voting:server-only-marker:08p` |
| `.github/workflows/check.yml` YAML & 5 `.ps1` ASCII/LF checks | `PASS` | Valid YAML; all 5 `.ps1` scripts pure ASCII, LF-only, no BOM |
| Native Windows non-elevated `verify-windows` execution (`ci_windows_standard_user.ps1` + `icacls` + `shop-test.ps1`) | `BLOCKED` (locally on macOS) / `PENDING` (GitHub Actions) | Cannot execute Windows `New-LocalUser`/`icacls`/`pwsh` natively on macOS; ready to run once committed and pushed to GitHub Actions |
| GitHub Actions `verify-linux` + `verify-windows` run on corrected commit | `PENDING` | Changes are uncommitted locally per instructions |
| Real Unreal Engine packaged dedicated server + 2-client Windows multiplayer run | `PENDING` | Simulated Lua tests do not substitute for real Unreal execution; use `forma-voting-test-1.0.0` bundle and `WINDOWS_RUNBOOK.md` |

---

## 08P Windows ACL Correction — Private Profile File Permissions

- **Original failed commit:** `97e51f683ac125375ec72c0fb8d4168946988035`
- **Original failed GitHub Actions run:** `https://github.com/FormaGame/packs/actions/runs/53111425450` (Linux job passed; Windows job `164466030079` failed at `forma --offline server validate --json`)
- **Observed Windows error:** `{"code":"invalid_profile","error":"invalid_profile: protect server.toml: Access is denied. (os error 5)","ok":false,"schema":1}`
- **Pinned baseline (unchanged):** SDK `bb54f37f85ad1ab985b7a8fd54aa7c9be1928ed6`, canonical fingerprint `988ffbcdd1e26da08e65daed478978c9e800847100c18da7ac03aed13e4504ac`, CLI `9a7d51006c9116cee258798aea216a5222f86106`

### Root Cause

Both `scripts/voting_fixture.py` (`enforce_private_permissions`) and `scripts/voting-server-setup.ps1` (`Set-PrivateAcl`) ran `icacls <profile> /inheritance:r /grant:r "*SID:(OI)(CI)F" /T /Q`.

Tracing `FormaGame/cli`'s `src/server/profile.rs` and `src/server/platform.rs` against the Windows CI log showed:
1. `Profile::open_private(&root)` (`platform::private` on `voting/`) **passed**.
2. `Profile::validate_inner()` (`platform::private` on `experience/` and `operator/`, plus `NamedTempFile::new_in(&self.root)`) **passed**.
3. `protected(&config)` on `server.toml` (`regular(&config)` -> `File::open(path)` followed by `platform::private(path)`) **failed with `Access is denied. (os error 5)`**.

Applying `/inheritance:r /grant:r "*SID:(OI)(CI)F" /T` recursively stripped inherited ACEs from regular files (like `server.toml`) while passing directory-only inheritance flags `(OI)(CI)` to non-directory objects, leaving regular files with a protected empty DACL (`Access Denied` even to the owner) while directories received valid `OICI` ACEs.

### Permission Handling & Diagnostic Changes

- **`scripts/voting_fixture.py`:**
  - Replaced Windows `icacls /T` with explicit Win32 `advapi32.dll` (`ConvertStringSecurityDescriptorToSecurityDescriptorW` + `SetNamedSecurityInfoW` with `DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION`) applied atomically without transiently removing operator access:
    - Directories (top-down): `D:P(A;OICI;FA;;;<SID>)` (matches `FormaGame/cli`'s `platform::create_private` SDDL).
    - Regular files (after clearing any `READONLY` attribute): `D:P(A;;FA;;;<SID>)` (explicit FullControl, zero directory-only inheritance flags).
  - Updated `write_lf()` to write via a sibling temp file + `os.replace()` for atomic replacement.
  - Added `inspect_windows_acl()`, `evaluate_windows_acl_diagnostics()`, and `verify_windows_profile_permissions()` inspecting profile root, `server.toml`, `experience/`, `experience/forma.lock`, `operator/`, and all nested `operator/` config files before `forma server validate` (reporting process identity, operator SID, owner SID, attributes, DACL protection, explicit/inherited ACEs, read probe, and security descriptor probe on failure — never credentials or file contents).
  - Extended `cmd_verify_all` with idempotent ACL re-application, post-ACL readability checks (`server.toml` and `operator/config/demo.voting/server.json`), atomic `server.toml` replacement + re-seal, copied profile validation in a path containing spaces (`Voting Profile With Spaces/voting`), and explicit rejection of `Access is denied` / `os error 5` in negative `server validate` assertions.
- **`scripts/voting-server-setup.ps1`:**
  - Replaced `icacls /T` with native `.NET` `System.Security.AccessControl` (`DirectorySecurity` with `ContainerInherit | ObjectInherit` top-down on directories, `FileSecurity` with `InheritanceFlags::None` and `IsReadOnly = $false` on regular files, committed atomically via `Set-Acl`).
  - Made `Write-Utf8Lf` atomic (sibling temp file + `Move-Item -Force`).
  - Added `Get-PathAclDiagnostic` and `Assert-PrivateProfileAcl` before `Invoke-ServerValidate`, and enforced `Set-PrivateAcl` + `Invoke-ServerValidate` on `setup`, `grant-admin`, `revoke-admin`, and `seal`.
- **`scripts/ci_windows_standard_user.ps1`:**
  - Expanded non-elevated Windows standard-user regression coverage to exercise fresh `setup`, reading `server.toml` and nested `operator/config/demo.voting/server.json`, atomic `server.toml` replacement, idempotent `seal` reapplication, `grant-admin`, `revoke-admin`, copying an existing profile into a path containing spaces (`voting space profile test\voting`), negative tampered `operator/network.json` rejection (verifying `digest` failure and rejecting `Access is denied`/`os error 5`), and owned `cleanup -RemoveProfileDir`.
- **`tests/test_voting_fixture.py`:**
  - Updated/added unit tests verifying distinct directory (`D:P(A;OICI;FA;;;SID)`) vs file (`D:P(A;;FA;;;SID)`) SDDLs and top-down application order, `evaluate_windows_acl_diagnostics()` detection of empty protected DACLs / directory-only flags on files / non-operator SIDs, rejection of `Access is denied` in negative `server validate` checks, and `System.Security.AccessControl` usage (zero `icacls`) in `voting-server-setup.ps1`.

### Updated Voting Bundle SHA-256 Digests

| Artifact / File | SHA-256 |
| --- | --- |
| `dist/forma-voting-test-1.0.0.zip` | `385b789c84901720fa505577538103986b4820b8da4508a4f7e4342cc57d9fb8` |
| `dist/forma-voting-test-1.0.0/checksums.sha256` (28 files) | `aca9e19c0ef608ffa943a4bd1196769231792990c841dacf687b77eb786373e4` |
| `dist/forma-voting-test-1.0.0/voting/server.toml` | `1dbebc92ae1d747e776de87fae7c7a9784923769345bff4b5bf0fb1692d6ce94` |
| `dist/forma-voting-test-1.0.0/voting/experience/forma.lock` | `a25e175bff518730213dd1d449f9646160a272e5367014e33fb452c0becc3579` |

### Local Verification vs Outstanding Windows CI

| Check | Status | Notes |
| --- | --- | --- |
| `luac -p` + `lua tests/shop_behavior.lua` + `lua tests/voting_behavior.lua` (`Lua 5.4.9`) | `PASS` (local macOS) | All shop + voting 11-step + 16 lifecycle regressions passed, 0 orphans |
| `FORMA_CLI=$CLI python3 -m unittest discover -s tests -v` | `PASS` (local macOS) | 20/20 passed (includes mocked Windows SDDL & ACL diagnostic regressions) |
| `scripts/check.py`, `scripts/fixtures.py --check`, `shop_scenarios.py verify-all`, `voting_fixture.py verify-all` | `PASS` (local macOS) | All historical, shop, and voting checks + spaced-path & negative checks passed |
| Double-build determinism (`forma-voting-test-1.0.0` & `forma-shop-test-1.0.0`), `checksums.sha256`, `forma-sdk/scripts/server.py profile`, `forma server validate` | `PASS` (local macOS) | Byte-identical directories & zips; packaged `voting/` validated cleanly |
| `.github/workflows/check.yml` YAML & 5 `.ps1` pure-ASCII LF checks | `PASS` (local macOS) | Valid YAML; pure ASCII LF across all PowerShell scripts |
| Real Windows `verify-windows` execution (Win32 `SetNamedSecurityInfoW`, `System.Security.AccessControl`, `ci_windows_standard_user.ps1`, `shop-test.ps1`, artifact upload) | `PENDING` (Windows GitHub Actions) | Cannot run Win32 NTFS ACL APIs on macOS; ready to execute on commit/push |
| Real Windows Unreal Engine dedicated server + 2-client verification | `PENDING` (Windows Unreal) | Run with downloaded `forma-voting-test-1.0.0` artifact after CI succeeds |

---

## 08P Windows ACL Hotfix — PowerShell `Set-Acl` `SeSecurityPrivilege` Removal

- **Original failing commit:** `306217cc4e29cf052f9540ddb216d9efd6144a8d`
- **Original failing workflow:** `https://github.com/FormaGame/packs/actions/runs/53119515700` (Linux job passed; Windows Python `verify-all` + all 20 Python unit tests passed; Windows job `164491406704` failed inside `scripts/voting-server-setup.ps1` at line 133)
- **Exact error:** `Set-Acl: The process does not possess the 'SeSecurityPrivilege' privilege which is required for this operation.`
- **Pinned baseline (unchanged):** SDK `bb54f37f85ad1ab985b7a8fd54aa7c9be1928ed6`, canonical fingerprint `988ffbcdd1e26da08e65daed478978c9e800847100c18da7ac03aed13e4504ac`, CLI `9a7d51006c9116cee258798aea216a5222f86106`

### Root Cause

In `scripts/voting-server-setup.ps1` (`Set-PrivateAcl`), persisting fresh `DirectorySecurity` and `FileSecurity` objects via PowerShell's `Set-Acl` cmdlet under PowerShell 7 as a non-elevated Windows standard user triggered a security-descriptor operation requiring `SeSecurityPrivilege` (SACL / audit access), which standard users intentionally do not possess.

### Files Changed & Exact Correction

- `scripts/voting-server-setup.ps1`:
  - Added typed helpers `Set-DirectoryPrivateAcl` and `Set-FilePrivateAcl` using explicit runtime capability detection (`("System.IO.FileSystemAclExtensions" -as [type])`):
    - PowerShell 7+: `[System.IO.FileSystemAclExtensions]::SetAccessControl([System.IO.DirectoryInfo]$Directory, [System.Security.AccessControl.DirectorySecurity]$Acl)` and `[System.IO.FileSystemAclExtensions]::SetAccessControl([System.IO.FileInfo]$File, [System.Security.AccessControl.FileSecurity]$Acl)`.
    - Windows PowerShell 5.1 fallback: `$Directory.SetAccessControl($Acl)` and `$File.SetAccessControl($Acl)`.
  - Replaced both `Set-Acl` calls in `Set-PrivateAcl` with `Set-DirectoryPrivateAcl` and `Set-FilePrivateAcl` so only modified DACL sections (`DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION`) are persisted without touching Owner, Group, or SACL (`SeSecurityPrivilege` is never requested).
- `scripts/ci_windows_standard_user.ps1`:
  - Added an explicit readability assertion for `operator\network.json` alongside `server.toml` and `operator\config\demo.voting\server.json` in the non-elevated standard-user lifecycle regression suite.
- `tests/test_voting_fixture.py`:
  - Added assertions verifying `scripts/voting-server-setup.ps1` uses `[System.IO.FileSystemAclExtensions]::SetAccessControl(`, retains `$Directory.SetAccessControl($Acl)` and `$File.SetAccessControl($Acl)` for PowerShell 5.1 compatibility, and does **not** invoke `Set-Acl` or `icacls`.

### Security Properties Preserved

- Resulting directory DACLs remain `D:P(A;OICI;FA;;;{operator_sid})` (protected inheritance, operator-only `FullControl`, `ContainerInherit | ObjectInherit`).
- Resulting regular file DACLs remain `D:P(A;;FA;;;{operator_sid})` (protected inheritance, operator-only `FullControl`, `InheritanceFlags::None`).
- Existing ownership, group, and SACL/audit descriptors are left untouched; no elevation, `SeSecurityPrivilege`, `SeTakeOwnershipPrivilege`, `Everyone`, or `Users` grants were introduced.
- Top-down directory application, explicit file application, atomic `Write-Utf8Lf`, `Assert-PrivateProfileAcl` diagnostics, `forma --offline server validate --json`, and owned cleanup safeguards remain intact.

### Updated Voting Bundle Checksums

- `dist/forma-voting-test-1.0.0.zip` SHA-256: `3a2c3fe7717e7bcaf82a2eabaf4e1c628daee10fdfc551763d78b3327948c6a5`
- `dist/forma-voting-test-1.0.0/checksums.sha256` SHA-256: `54b0dd016f2bcbde42fcda218110ab29885af30ad89fa10521c01fe0cdaaf5b6`

### Local Test Results vs Outstanding Windows Verification

- `PASS` (local macOS): `luac -p`, `lua tests/shop_behavior.lua`, `lua tests/voting_behavior.lua` (`Lua 5.4.9`), `FORMA_CLI=$CLI python3 -m unittest discover -s tests -v` (`20/20` passed), `scripts/check.py`, `scripts/fixtures.py --check`, `scripts/shop_scenarios.py verify-all`, `scripts/voting_fixture.py verify-all`, deterministic voting bundle double-build & `checksums.sha256`, and pure-ASCII LF check across all 5 `.ps1` scripts.
- `PENDING` (Windows GitHub Actions): Native non-elevated PowerShell 7 execution of `scripts/voting-server-setup.ps1` and the 16-item `scripts/ci_windows_standard_user.ps1` regression suite on `windows-2025`, plus Windows bundle assembly and artifact upload.
- `PENDING` (Windows Unreal): Real packaged dedicated server + two-client execution.

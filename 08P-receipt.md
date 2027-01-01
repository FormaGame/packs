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

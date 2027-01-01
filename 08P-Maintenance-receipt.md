# 08P Maintenance Receipt — Windows Compatibility & Atomic Voting

- **Status:** `PARTIAL` (all local macOS, Lua 5.4.9, Python, CLI, pinned-SDK `bb54f37`, and deterministic bundle checks passed; previous Windows ACL hotfix `3ff0574` already passed both Linux and Windows GitHub Actions in run `53165040866`; new atomic `State.BatchSet`, Unicode+spaced, and PowerShell 5.1 additions are ready for GitHub Actions and subsequent Windows Unreal Engine dedicated-server verification).
- **Do not push, publish, or tag:** All changes remain uncommitted in `FormaGame/packs` for review. No sibling repositories were modified.

## Pinned Compatibility Baseline

| Component | Revision / Fingerprint |
| --- | --- |
| `FormaGame/packs` base `HEAD` | `3ff05743766b9d02e86164226cd31795e7ec7b3f` |
| `FormaGame/sdk` (pinned baseline) | `bb54f37f85ad1ab985b7a8fd54aa7c9be1928ed6` (distribution `bb8ca98a30bea2b4b241f271c77630236acbd1c6`) |
| Canonical SDK 1.0.0 Fingerprint | `988ffbcdd1e26da08e65daed478978c9e800847100c18da7ac03aed13e4504ac` |
| `FormaGame/cli` (pinned baseline) | `9a7d51006c9116cee258798aea216a5222f86106` |
| `FormaGame/forma` runtime baseline | `73a06c8bd0e6c5cbd504b2062c25f39e6c082c3c` |
| Local Lua runtime | `Lua 5.4.9` (`/opt/homebrew/opt/lua@5.4/bin/lua`) |

## 1. Root Causes

1. **Windows ACL `SeSecurityPrivilege` failure (Run `53119515700`, Job `164491406704`, commit `306217c`):**
   - `scripts/voting-server-setup.ps1` line 133 previously persisted fresh `DirectorySecurity`/`FileSecurity` objects through PowerShell's `Set-Acl` cmdlet. Under PowerShell 7 running as a genuinely non-elevated Windows standard user, `Set-Acl` requested `SeSecurityPrivilege` (SACL / audit access), failing with `The process does not possess the 'SeSecurityPrivilege' privilege which is required for this operation.`
2. **Non-atomic multi-key state writes in `demo.voting` server (`fixtures/voting/experience/packages/voting/server/main.lua`):**
   - `initializeState()` issued two separate `State.SetScoped` calls, and both `handleCastVote()` and `handleResetRound()` issued two separate `State.CompareAndSet` calls (`server:voting.private` followed by `global:voting.public`).
   - If the first write succeeded and the second write conflicted or failed, `voting.private` and `voting.public` could diverge (recording a player's vote without incrementing public totals, or advancing private round numbers without updating public round state).

## 2. Implemented Corrections

### Windows Compatibility & Consistent Private DACLs
- **`scripts/voting-server-setup.ps1`** (building on verified commit `3ff0574` which passed GitHub Actions run `53165040866` on both `verify-linux` and `verify-windows`):
  - Uses typed `.NET` DACL-only persistence (`[System.IO.FileSystemAclExtensions]::SetAccessControl` on PowerShell 7+ and `$Directory.SetAccessControl($Acl)` / `$File.SetAccessControl($Acl)` on Windows PowerShell 5.1) applying `D:P(A;OICI;FA;;;{sid})` top-down on directories and `D:P(A;;FA;;;{sid})` on regular files without requesting Owner, Group, or SACL (`SeSecurityPrivilege`).
  - Replaced `Get-FileHash` in `Get-Sha256` with direct `[System.Security.Cryptography.SHA256]::Create()` for reliable Windows PowerShell 5.1 + PowerShell 7 behavior on Unicode/spaced/literal paths without module auto-loading assumptions.
  - Preserves atomic file writes (`Write-Utf8Lf`), pre-validation ACL diagnostics (`Assert-PrivateProfileAcl`), `forma --offline server validate --json`, and ownership-verified cleanup.
- **`scripts/voting_fixture.py`:**
  - Keeps Win32 `advapi32.dll` `SetNamedSecurityInfoW` (`DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION`) with identical SDDLs (`D:P(A;OICI;FA;;;{sid})` for directories, `D:P(A;;FA;;;{sid})` for files), atomic `write_lf`, and pre-validation Win32 ACL diagnostics.
  - Added Unicode + spaced path validation (`Voting Café Space/voting`) alongside `Voting Profile With Spaces/voting`.
  - Updated `WINDOWS_RUNBOOK.md` generation to include a complete 11-step expected command transcript table usable by Claude on Windows without editing source code.
- **`scripts/ci_windows_standard_user.ps1`:**
  - Added idempotent repeated `setup`, Unicode + spaced path (`voting café space test\voting`), and Windows PowerShell 5.1 (`System32\WindowsPowerShell\v1.0\powershell.exe`) `setup`/`seal`/`cleanup` verification under the non-elevated standard user.

### Atomic Voting State (`Forma.State.BatchSet`)
- **`fixtures/voting/experience/packages/voting/server/main.lua`:**
  - Verified exact SDK `1.0.0` contract (`Forma.State.BatchSet(entries: FormaStateBatchEntry[]) -> FormaStateBatchSetResult`, where each entry is `{ address = FormaStateAddress, revision = integer, value = FormaPayload }` and `revision = 0` tests absence) and `FormaGame/forma` `73a06c8` `RuntimeInventory.json` / `RuntimeCoverage.md` (`Packaged Shipping tested` on `server`, capability `state.write`).
  - Updated `initializeState()`, `handleCastVote()`, and `handleResetRound()` to commit both `server:voting.private` and `global:voting.public` in a single atomic `Forma.State.BatchSet(...)` transaction using their live pre-commit revisions.
  - Preserved single-key `Forma.State.CompareAndSet` for `handleCloseRound()` and `Forma.Server.OnConnection` presence updates, all permission checks (`voting.vote`, `voting.admin`), round/option/payload validation, and zero-orphan `OnStop` cleanup.
- **`fixtures/voting/server.toml` & `fixtures/voting/README.md`:**
  - Regenerated deterministic `lockSha256` (`72a7267031e4ffa95bdbd52a952fb47d820d7fa3f8edc75834e20eca9ac5800a`) using pinned CLI `9a7d510` and updated tutorial documentation for `Forma.State.BatchSet`.

## 3. Atomicity Verification (`tests/voting_behavior.lua` & `tests/test_voting_fixture.py`)

Implemented spec-compliant two-phase `Forma.State.BatchSet` in the multi-VM Lua 5.4 simulation (`tests/voting_behavior.lua`: validates 1–64 distinct addresses, pre-validates all expected revisions before any mutation, commits strictly increasing revisions in input order, replicates global entries after commit) and verified:
- **Valid atomic voting:** Commits via 1 `State.BatchSet` (0 split `CompareAndSet` calls), keeping `server:voting.private` and `global:voting.public` in lockstep.
- **Private revision mismatch during vote:** Returns `conflict`; neither private voter record nor public totals/revision change.
- **Public revision mismatch during vote:** Returns `conflict`; player is **never** recorded in `voting.private.voters` without updating `voting.public.total`, and subsequent retry succeeds cleanly.
- **Failed state transaction (`quota_exceeded` / `unavailable`):** Leaves both private and public state and revisions completely untouched.
- **Failed round reset (private mismatch, public mismatch, transaction failure):** Leaves `voting.private.round == voting.public.round == 1`, preserving all recorded voters and public totals; subsequent authorized reset atomically advances both keys to Round 2.
- **All existing scenarios preserved:** 11-step two-player scenario, 16 client request-lifecycle regressions, simultaneous votes, late join, disconnect/reconnect, unauthorized reset, invalid inputs, restart, public state consistency, private voter isolation, and 0 orphans.
- **`tests/test_voting_fixture.py`:** Asserts `State.BatchSet` is present in `server/main.lua` calls, verifies PS 5.1/Unicode checks in `ci_windows_standard_user.ps1`, and preserves all Windows ACL & negative-validation assertions.

## 4. Test Results & Packaging Digests

### Verification Matrix

| Check | Status | Notes |
| --- | --- | --- |
| `luac -p` + `lua tests/shop_behavior.lua` + `lua tests/voting_behavior.lua` (`Lua 5.4.9`) | `PASS` (local macOS) | Shop (9 scenarios) + Voting (11-step + 16 request lifecycle + atomic `BatchSet` suite), 0 orphans; verified both from repo and from unpacked bundles |
| `FORMA_CLI=$CLI python3 -m unittest discover -s tests -v` | `PASS` (local macOS) | `20/20` passed (`test_shop_scenarios.py` + `test_voting_fixture.py`) |
| `scripts/shop_scenarios.py verify-all` & `scripts/voting_fixture.py verify-all` against exact pinned SDK `bb54f37` + CLI `9a7d510` | `PASS` (local macOS) | Verified against exported `bb54f37` tree (`988ffbc...`): SDK-linked check, split marker isolation, `server validate`, spaced & Unicode (`Voting Café Space`) paths, all 4 negative checks |
| `forma-sdk/scripts/contract.py` (`references` + arity + role) & `server.py profile` | `PASS` (local macOS) | 14 client + 14 server calls (`State.BatchSet` verified), `Startup order ['demo.voting']` |
| `scripts/check.py` & `scripts/fixtures.py --check` (`fixtures/expected.json`) | `PASS` (local macOS) | Historical `forma.*` packs & 23 portable cases unchanged (zero diff) |
| Deterministic double-build & `checksums.sha256` (`forma-voting-test-1.0.0` & `forma-shop-test-1.0.0`) | `PASS` (local macOS) | Byte-identical trees and `.zip` archives; `server/main.lua`, `server/marker.lua`, and `demo.voting:server-only-marker:08p` excluded from client `.forma` |
| `.github/workflows/check.yml` YAML & 5 `.ps1` ASCII/LF checks | `PASS` (local macOS) | Valid YAML; pure ASCII, no BOM, LF-only |
| Prior Windows ACL hotfix (`3ff0574`, run `53165040866`) | `PASS` (GitHub Actions) | Both `verify-linux` (`164634033427`) and `verify-windows` (`164634033144`) succeeded |
| GitHub Actions `verify-linux` + `verify-windows` on new atomic-voting + PS 5.1/Unicode changes | `PENDING` (CI) | Changes are uncommitted locally; Windows-native execution of PS 5.1, Unicode paths, and updated bundle will run on push |
| Real Windows Unreal Engine dedicated server + 2-client execution | `PENDING` (Windows Unreal) | Simulated Lua tests do not replace real Unreal runtime verification |

### Updated Artifact & Archive SHA-256 Hashes

| Artifact / File | SHA-256 |
| --- | --- |
| `dist/forma-voting-test-1.0.0.zip` | `141ff752059e2441b5677e30737f30f48ab4e61970fcd8f3adcfb3c4dfda582a` |
| `dist/forma-voting-test-1.0.0/checksums.sha256` (28 files) | `bafac6a16ea92da13cd4f90eb2bf46d71ccfc77b806098dbb23c0d48ef1e3a1c` |
| `dist/forma-voting-test-1.0.0/voting/server.toml` | `bc631147c31278149d114eb844fafbda3cb778aa8a8e7509964e1db5f132d349` |
| `dist/forma-voting-test-1.0.0/voting/experience/forma.lock` | `72a7267031e4ffa95bdbd52a952fb47d820d7fa3f8edc75834e20eca9ac5800a` |
| `dist/forma-voting-test-1.0.0/archives/demo.voting-1.0.0.forma` | `a5e96560e596d15fadbbd5e93e826aebf49b53285ea22cce947ae442882e5297` |
| `dist/forma-voting-test-1.0.0/archives/demo.voting-1.0.0-client.forma` | `f519f276a2d963775704c700600eafb8e61edcc351d9b2d654bd86776ef0b80d` |
| `dist/forma-voting-test-1.0.0/archives/demo.voting-1.0.0-server.forma` | `cbb3eafcd6b19aa741778af6a85e5b83de14216d14f5de5fb6bdca546bcd6d64` |
| `dist/forma-shop-test-1.0.0.zip` | `a80e1649811308587d8a2945ae1b4c476880cb7ffa6a10d3da6bd472b95073f0` |
| `dist/forma-shop-test-1.0.0/checksums.sha256` (36 files) | `ea5d0173d77927137cbe93af5828516de995323a15deded29ea8f717200563f5` |
| `dist/forma-shop-test-1.0.0/experience/forma.lock` | `b59489419d34addc2fcee208c89434c8f34b1e368f78505655411ea0862e13d1` |

## 5. Required Windows & Unreal Integration Instructions (For Claude on Windows)

Extract `forma-voting-test-1.0.0` (from GitHub Actions artifact or `dist/forma-voting-test-1.0.0.zip`) in a **standard non-elevated Windows terminal** (no source edits required; full transcript is bundled in `WINDOWS_RUNBOOK.md`):

1. **Verify bundle integrity:** Check `checksums.sha256` using the PowerShell snippet in `WINDOWS_RUNBOOK.md`.
2. **Create isolated private profile (owner-only DACLs, leaf directory named `voting`):**
   ```powershell
   powershell -ExecutionPolicy Bypass -File scripts\voting-server-setup.ps1 -Action setup -ProfileDir C:\FormaTest\voting -Cli forma.exe
   ```
   Optional operator grant for step 10 (`/vote reset`):
   ```powershell
   powershell -ExecutionPolicy Bypass -File scripts\voting-server-setup.ps1 -Action grant-admin -ProfileDir C:\FormaTest\voting -AdminPlayerId 00000000-0000-4000-8000-000000000001 -Cli forma.exe
   ```
3. **Validate, activate dedicated server artifact, and start (from inside `C:\FormaTest\voting`):**
   ```powershell
   cd C:\FormaTest\voting
   forma.exe --offline server validate --json
   forma.exe --offline server install --artifact <server-artifact-dir> --public-key <base64-pubkey> --manifest-sha256 <sha256>
   forma.exe server start
   ```
4. **Launch two packaged Forma clients** with separate `-FormaSaved` directories and `-FormaExperience=C:\FormaTest\voting\experience`, join `127.0.0.1:7777`, and verify all 11 steps in `WINDOWS_RUNBOOK.md` and `expected-messages.json`.
5. **Stop and clean up:**
   ```powershell
   cd C:\FormaTest\voting
   forma.exe server stop
   cd ..
   powershell -ExecutionPolicy Bypass -File scripts\voting-server-setup.ps1 -Action cleanup -ProfileDir C:\FormaTest\voting -RemoveProfileDir
   ```

## 6. Remaining Limitations

1. **Private `FormaGame/forma` C++ inspection via GitHub API:** Fetching `Source/Forma/Private/Lua/Bindings/FormaLuaNetwork.cpp` and `Source/Forma/Private/FormaRoutes.cpp` via `gh api` returned `HTTP 403` due to `FormaGame` organization OAuth App access restrictions, and `FormaGame/forma` is not cloned locally on this Mac. `Forma.State.BatchSet` was verified against the pinned `FormaGame/sdk` `bb54f37` contract (`FormaStateBatchEntry`, `FormaStateBatchSetResult`, `contract/v1/server/README.md`) and the previously exported `FormaGame/forma` `73a06c8` `RuntimeInventory.json` and `RuntimeCoverage.md` (`Packaged Shipping tested` on `server`).
2. **Local sibling SDK checkout drift:** The local `/Users/dan/Documents/Developer/forma-sdk` checkout has moved ahead to an unfinished SDK fingerprint (`ee30f078...`). All verification was executed cleanly against an exported snapshot of the exact pinned SDK commit `bb54f37f85ad1ab985b7a8fd54aa7c9be1928ed6` (`988ffbc...`) without modifying `/Users/dan/Documents/Developer/forma-sdk`.
3. **Runtime boundaries unchanged:** Development player identity (pending 08G), ephemeral in-memory state (`storage.mode = "memory"`), connected-player live reload refusal (`restart_required`), and manual `-FormaExperience` client staging (pending 08H) remain as documented in `fixtures/voting/README.md`.

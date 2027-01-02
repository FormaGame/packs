# Forma Multiplayer Voting Experience (`demo.voting`)

> **Local Framework 1.0.0 multiplayer test experience — also referenced by official recipe `recipes/forma.voting/`.**
> Built strictly against Forma Framework `1.0.0` (09D canonical SDK fingerprint `9e61eba9e25d79c743fd0e36f8ee3e64a504a254502be7f50c47404893e93bb5`, SDK `428e49afaa91c4aca8e7aeafe2b2f513f767ea7c`, CLI 09B committed baseline `8075caae4b563fe430faa8125e1c69f4ba30e1fa` / pending 09E for 09D compatibility, Unreal 09C receipt baseline `0e25df4cab87d5205506eb9292004e5dfbb5f747`). Uses **only** bindings verified as implemented in `FormaGame/forma` `Docs/RuntimeCoverage.md`.

## What This Resource Demonstrates

An independent third-party creator can build a complete server-authoritative multiplayer gameplay loop in Lua without modifying Unreal Engine or writing C++:

- **Default Question:** `"What should the next activity be?"`
- **Default Options:** `1. Street racing`, `2. Exploration`, `3. Free roam`
- **Commands:** `/vote`, `/vote 1`, `/vote 2`, `/vote 3`, `/vote results`, plus operator-only `/vote close` and `/vote reset`.
- **Server Authority:** The server VM owns the active round, question, options, totals, eligibility, private per-player vote records, round closure, and round reset. Client-supplied identity, counts, or eligibility are never trusted.
- **Zero-Polling Synchronization & Atomic State:** Public voting state and server-private voter records commit together atomically via `Forma.State.BatchSet` (with per-key revision checks on both `scope = "server"` and `scope = "global"`) and push automatically to clients via `Forma.State.SubscribeScoped`, including on late join and reconnect.
- **Strict Client/Server Separation:** Private voter records live in `scope = "server"` state (`voting.private`), server-only config (`voting.audit_tag`) stays in `operator/config/demo.voting/server.json`, and `server/marker.lua` proves server scripts never enter client split packages.

## Files in This Fixture

| Path | Role |
|---|---|
| `experience/experience.toml` | Local experience manifest binding `demo.voting` |
| `experience/packages/voting/package.toml` | Resource manifest (`runtime = "^1.0.0"`, exact capabilities, `shared`/`client`/`server` scripts) |
| `experience/packages/voting/shared/config.lua` | Pure question/option defaults, route definitions, state addresses, and formatting helpers |
| `experience/packages/voting/server/marker.lua` | Harmless server-only marker (`demo.voting:server-only-marker:08p`) for split-package verification |
| `experience/packages/voting/server/main.lua` | Authoritative voting state machine, route handlers, permission checks, and cleanup |
| `experience/packages/voting/client/main.lua` | `/vote` command handler, state subscription, request error/timeout handling, and cleanup |
| `operator/network.json` | Declared `toServer` request routes (`vote.cast`, `vote.close`, `vote.reset`) |
| `operator/security.json` | Least-privilege role-separated capability grants (`client` vs `server`) |
| `operator/access.json` | Player permissions (`everyone` gets `voting.vote` only; `voting.admin` is restricted to explicit operator player UUIDs) |
| `operator/config/demo.voting/*.json` | Public config (`rules.json`, `defaults.json`) and server-only config (`server.json`) |
| `server.toml` | Sealed canonical SDK server schema 1 profile |
| `expected-messages.json` | Deterministic expected outputs for all scenarios including the 11-step two-player flow |

## State Lifecycle, Reconnect & Identity Boundaries

- **Disconnect & Reconnect (Same Round):** `Forma.Server.OnConnection` records peer presence in `voting.private.connected` without clearing `voting.private.voters`. Reconnecting players immediately see the current `voting.public` state and remain prevented from voting twice in the same round.
- **Full Resource or Server Restart:** Replicated `State` is ephemeral (`storage.mode = "memory"`). Restarting `demo.voting` or the dedicated server begins a fresh generation at Round 1 (`open`, zero tallies). No unsupported persistence dependency is used.
- **Reload Restriction with Connected Players:** Per `Docs/ResourceNetworking.md` and `Docs/ServerManagement.md`, live reload is refused (`restart_required`) while players are connected or when client/shared files, routes, or policies change. Server-only restart works cleanly; `OnStop` unsubscribes all network, state, session, event, and connection handles and cancels pending tasks so duplicate handlers never accumulate.
- **Development Identity Limitation (Pending 08G):** Until assignment 08G delivers verified account identity and encrypted transport, player IDs come from development session admission (`data/players.json`). One-vote-per-round enforcement holds per admitted development player ID and does **not** yet guarantee permanent account-level sybil resistance on untrusted public networks.

## Developer Tutorial: Customizing `demo.voting`

### 1. Change the Question or Options

Option A — Operator config override (no Lua edit required):
Edit `operator/config/demo.voting/defaults.json` (`voting.question`, `voting.option1`, `voting.option2`, `voting.option3`) and re-seal `server.toml` with `python3 scripts/voting_fixture.py seal --profile <profile-dir>`.

Option B — Package defaults:
Edit `VotingConfig.defaultQuestion` and `VotingConfig.defaultOptions` in `experience/packages/voting/shared/config.lua` (keep `VotingConfig.optionCount` in sync), then run `forma install --offline` and re-seal `server.toml`.

### 2. Add a Command

In `experience/packages/voting/client/main.lua`, either add a new branch inside `handleVoteCommand` (for `/vote <subaction>`) or call `Forma.Commands.Register("<name>", { description = "...", execute = ... })` and unregister it inside `Forma.Resources.OnStop` via `Forma.Commands.Unregister("<name>")`.

### 3. Validate Votes on the Server

All validation belongs in `handleCastVote` inside `server/main.lua`:
1. Read player identity exclusively from `context.sender` (injected by the native transport).
2. Enforce `Forma.Permissions.Has("voting.vote", sender)`.
3. Verify integer `payload.round == activeRound`, `status == "open"`, `1 <= payload.option <= optionCount`, and `private.voters[sender] == nil`.
4. Commit both `voting.private` and `voting.public` atomically in one `Forma.State.BatchSet` transaction using their live pre-commit revisions so a conflict or failure never leaves partial state.

### 4. Synchronize State Without Polling

- Commit mutually dependent private (`scope = "server"`) and public (`scope = "global"`) updates together using `Forma.State.BatchSet` with each address's expected `revision` (and use `Forma.State.CompareAndSet` for single-key updates such as closing a round or updating presence).
- Keep sensitive or per-player records on `{ scope = "server", key = "voting.private" }` — Unreal rejects client reads on `scope = "server"`.
- Subscribe once on clients via `Forma.State.SubscribeScoped` and unsubscribe in `OnStop` via `Forma.Subscriptions.Unsubscribe`.

### 5. Add Another Network Route

1. Add the topic and exact primitive `fields` / `reply` schema under `routes["demo.voting"].toServer` (or `toClient`) in `operator/network.json`. Never declare `sender` or `requestId`.
2. Add the matching topic constant and `{ fields = { ... } }` table in `shared/config.lua`.
3. Register the handler with `Forma.Network.On(topic, schema, handler)` on the receiving side and unsubscribe its handle in `OnStop`.
4. Call `Forma.Network.Request` (or `Send` / `Broadcast` / `SendTo` with the matching capability in `package.toml` and `operator/security.json`).
5. Re-seal `server.toml` so `[operator].network` matches the updated `operator/network.json` SHA-256.

## Build, Split Verification & Offline Validation

From repository root (using pinned CLI `9a7d510` and SDK `bb54f37`):

```sh
# 1. Validate and build full + client + server split archives
forma --offline validate fixtures/voting/experience/packages/voting
forma --offline build --split fixtures/voting/experience/packages/voting
forma --offline inspect fixtures/voting/experience/packages/voting/dist/demo.voting-1.0.0.forma
forma --offline inspect fixtures/voting/experience/packages/voting/dist/demo.voting-1.0.0-client.forma
forma --offline inspect fixtures/voting/experience/packages/voting/dist/demo.voting-1.0.0-server.forma

# 2. Run complete offline audit, split-marker check, server profile validation, and negative tests
python3 scripts/voting_fixture.py verify-all --cli /path/to/forma --sdk /path/to/forma-sdk

# 3. Run Lua 5.4 multiplayer simulation tests (not a substitute for Unreal execution)
lua5.4 tests/voting_behavior.lua

# 4. Run Python unit & CLI integration tests
FORMA_CLI=/path/to/forma python3 -m unittest discover -s tests -v

# 5. Assemble the portable Windows distribution bundle (for 08H / Claude Windows testing)
python3 scripts/voting_fixture.py package --cli /path/to/forma --output dist/forma-voting-test-1.0.0 --zip dist/forma-voting-test-1.0.0.zip --overwrite
```

## Windows Dedicated Server Testing Procedure (For Real Unreal Verification)

Run on Windows with the packaged Forma `1.0.0` dedicated server (`09C` / `23373c3`), two packaged Forma game clients, and an **explicit trusted Framework 1.0.0 CLI executable path** (never bare `forma.exe` from global `PATH`):

1. **Prepare an isolated private server profile** (never inside the server install directory or `%LOCALAPPDATA%`):
   ```powershell
   powershell -ExecutionPolicy Bypass -File scripts\voting-server-setup.ps1 -Action setup -ProfileDir C:\FormaTest\voting -Cli C:\FormaKit\forma.exe
   ```
   Optional: to grant a specific test player UUID `voting.admin` for step 10 (`/vote reset`), pass `-AdminPlayerId <lowercase-uuid>` (the script updates `operator\access.json` and re-seals `server.toml` atomically):
   ```powershell
   powershell -ExecutionPolicy Bypass -File scripts\voting-server-setup.ps1 -Action grant-admin -ProfileDir C:\FormaTest\voting -AdminPlayerId 00000000-0000-4000-8000-000000000001 -Cli C:\FormaKit\forma.exe
   ```
2. **Validate the sealed profile offline:**
   ```powershell
   cd C:\FormaTest\voting
   C:\FormaKit\forma.exe --offline server validate --json
   ```
3. **Activate an approved dedicated server build (if not already installed in this profile) and start via the CLI** (run from inside `C:\FormaTest\voting`, or pass `--profile voting` if registered):
   ```powershell
   cd C:\FormaTest\voting
   C:\FormaKit\forma.exe --offline server install --artifact <path-to-server-artifact-dir> --public-key <base64-pubkey> --manifest-sha256 <sha256>
   C:\FormaKit\forma.exe server start
   ```
   In a second terminal inside `C:\FormaTest\voting`, inspect status and loaded resources:
   ```powershell
   cd C:\FormaTest\voting
   C:\FormaKit\forma.exe server status --json
   C:\FormaKit\forma.exe server resources list --json
   C:\FormaKit\forma.exe server players --json
   ```
4. **Launch two clients** with separate saved folders (`-FormaSaved=C:\FormaTest\playerA`, `-FormaSaved=C:\FormaTest\playerB`) and the matching installed client experience (`-FormaExperience=C:\FormaTest\voting\experience`, approved in Developer Mode for Shipping).
5. **Execute the 11-step multiplayer scenario** (exact expected outputs in `expected-messages.json`):
   1. Player A joins `127.0.0.1:7777` -> sees Round 1 (`open`, `0/0/0`, `Total: 0`).
   2. Player B joins `127.0.0.1:7777` -> sees Round 1 (`open`, `0/0/0`, `Total: 0`).
   3. Player A runs `/vote 1` -> accepted (`1:1, 2:0, 3:0, Total: 1`).
   4. Player B runs `/vote 2` -> accepted (`1:1, 2:1, 3:0, Total: 2`).
   5. Both run `/vote results` -> matching totals (`1) Street racing: 1, 2) Exploration: 1, 3) Free roam: 0 | Total: 2`).
   6. Player A runs `/vote 3` -> refused (`conflict`: `You have already voted in round 1`); totals stay `Total: 2`.
   7. Player B disconnects (`FormaLeave` or UI Leave).
   8. Player B reconnects to `127.0.0.1:7777`.
   9. Both run `/vote results` -> consistent `Total: 2`; Player B attempting `/vote 3` is still refused (`conflict`).
   10. Ordinary player running `/vote reset` is refused (`permission_denied`); authorized operator with `voting.admin` runs `/vote reset` -> accepted (`Round 2 (open)`).
   11. Both run `/vote results` -> `Round 2 (open) | ... | 1) Street racing: 0, 2) Exploration: 0, 3) Free roam: 0 | Total: 0`.
6. **Stop cleanly & tear down:**
   ```powershell
   cd C:\FormaTest\voting
   C:\FormaKit\forma.exe server stop
   cd ..
   powershell -ExecutionPolicy Bypass -File scripts\voting-server-setup.ps1 -Action cleanup -ProfileDir C:\FormaTest\voting -RemoveProfileDir
   ```

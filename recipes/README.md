# Official Forma Framework 1.0.0 Deployment Recipes

This directory contains the authoritative 09D declarative deployment recipes (`schemas/server/recipe.schema.json`), validated package settings sidecars (`schemas/server/settings.schema.json`), deterministic locks, and the Manager-consumable recipe index (`recipes/index.json`).

- **Framework:** `1.0.0`
- **Canonical 09D SDK Fingerprint:** `9e61eba9e25d79c743fd0e36f8ee3e64a504a254502be7f50c47404893e93bb5` (`428e49afaa91c4aca8e7aeafe2b2f513f767ea7c`)
- **Distribution Source Class:** Recipes in this repository use `"source": "local"` with `"publisher": "forma.official"` until production HTTPS recipe hosting and production Ed25519 signing keys are provisioned (per 09D `specs/deployment.md`, local files never claim `"source": "official"` without a trusted HTTPS origin and detached `recipe.sig`).

## Included Official Recipes

| Recipe ID | Name | Purpose | Packages | Execution Modes |
| --- | --- | --- | --- | --- |
| `forma.base` | Forma Base (Greybox) | Minimal private Greybox dedicated server with sensible defaults and no custom user scripts | None (`experience = "none"`) | `dedicated` |
| `forma.empty` | Forma Empty Starter | Minimal supported blank creator deployment with valid client & server Lua entry points (`packages/forma.empty`) | `forma.empty@1.0.0` | `dedicated`, `standalone` |
| `forma.voting` | Forma Voting Experience | Complete server-authoritative multiplayer voting experience (`demo.voting@1.0.0`) with atomic `State.BatchSet` commits and 09D validated package settings | `demo.voting@1.0.0` | `dedicated` |

## Package Settings (`forma.voting`)

`recipes/forma.voting/settings/demo.voting.settings.json` exposes eight validated settings lowered automatically to `operator/config/demo.voting/{rules.json, defaults.json, server.json}` — no manual Lua editing is required:

| Key | Group | Kind | Visibility | Default | Apply Behavior |
| --- | --- | --- | --- | --- | --- |
| `voting.question` | `prompt` | `string` (1–128) | `public` | `"What should the next activity be?"` | `reload` (empty-server reload or restart) |
| `voting.option1` | `prompt` | `string` (1–128) | `public` | `"Street racing"` | `reload` |
| `voting.option2` | `prompt` | `string` (1–128) | `public` | `"Exploration"` | `reload` |
| `voting.option3` | `prompt` | `string` (1–128) | `public` | `"Free roam"` | `reload` |
| `voting.min_votes_to_close` | `behavior` | `integer` (0–128) | `public` | `0` | `reload` |
| `voting.allow_tie_close` | `behavior` | `boolean` | `public` | `true` | `reload` |
| `voting.announce_peer_events` | `server` | `boolean` | `server` | `true` | `reload` |
| `voting.audit_tag` | `server` | `string` (1–64) | `server` | `"demo-voting-server-only-config"` | `restart` (always requires full server restart) |

> **Reload vs. Restart Rule:** Fields marked `apply = "reload"` can be applied by an empty-server resource reload or full restart. While players are connected, Unreal refuses live reload (`restart_required`), so changing any setting on a populated server requires a server restart. Changing `voting.audit_tag` (`apply = "restart"`) always requires a full server restart.

## Declarative Provisioning & Offline Verification

Provision any recipe cleanly into a private directory without source checkouts, manual file copies, or arbitrary shell scripts (requires an explicit Framework 1.0.0 CLI path — never bare `forma` from global `PATH`):

```sh
# Validate all recipes, settings, locks, and recipes/index.json against the 09D SDK
python3 scripts/recipes.py verify-all --cli /path/to/forma --sdk /path/to/forma-sdk

# Provision a clean server profile from a recipe (e.g. forma.base, forma.empty, or forma.voting)
python3 scripts/recipes.py deploy --recipe forma.voting --output /tmp/forma-profiles/voting --cli /path/to/forma \
  --override voting.question="Which track next?" \
  --override voting.min_votes_to_close=2 \
  --override voting.allow_tie_close=false

# Build the offline verified recipe distribution bundle
python3 scripts/recipes.py package --cli /path/to/forma --output dist/forma-recipes-1.0.0 --zip dist/forma-recipes-1.0.0.zip --overwrite
```

Once Phase 09E lands in `FormaGame/cli` and Phase 09G lands in `FormaGame/manager`, Manager and CLI will consume `recipes/index.json`, each `recipe.json`, and `settings.json` directly through the shared management library.

## Future Planned Examples (Documentation Only)

The following higher-level gameplay ecosystems are **not** included as recipes yet because their underlying frameworks are not implemented in the current runtime:
- Roleplay (`forma.rp`)
- Racing (`forma.racing`)
- Survival (`forma.survival`)
- Economy & Jobs (`forma.economy`)

No nonfunctional stub recipes are shipped for these future systems.

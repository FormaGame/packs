# Forma example packs

Each resources/ or bundles/ directory maps to the package ID forma.<directory>. Names are declared in package.toml. All examples use schema 1, version 1.0.0 and the provisional [SDK contract](https://github.com/FormaGame/sdk) 0.1.0.

From the repository root, with the Rust CLI on PATH:

```sh
forma validate resources/hello
forma build resources/hello
forma inspect resources/hello/dist/forma.hello-1.0.0.forma
cd experiences/playground
forma install --offline
forma tree
forma install --frozen
```

The playground binds relative paths in experience.toml. The forma.examples bundle is the only direct requirement. It supplies [hello](resources/hello/README.md), [example commands](resources/example-commands/README.md) and a dependency example that logs shared initialization before checking its two dependencies. Each resource installs once. The bundle only appears in the lockfile. Run `python3 scripts/check.py` at repository root to test a relocated copy and repeat builds.

## Windows compatibility

Run `python scripts/fixtures.py --cli C:/Dev/forma.exe` with Python 3.9 or later and the released 0.1.0 CLI or the updated build. Add `--check` with the updated build and a Lua 5.4 compiler on PATH. The default output fixtures/generated must be absent. Pass `--output NewDirectory` for another run. Copy the entire output tree to Windows. Each child is a standalone experience with relative sources. Compare its CLI command and native discovery with [expected results](fixtures/expected.json). Run each command from its case directory. The runtime column records future expectations. Use metadata-only native tests for invalid cases. Never execute invalid scripts.

The current native discovery layer checks integrity, script paths and dependency order. Syntax requires Lua 5.4. Runtime version and unsupported capability enforcement remain open. The command and lifecycle examples await a compatible development client.

## Local test fixtures vs. official packs

- **Official packs (`resources/`, `bundles/`, `experiences/playground/`)** use the `forma.*` namespace (`forma.hello`, `forma.example-commands`, `forma.example-dependencies`, `forma.examples`) and remain frozen regression inputs until namespace promotion.
- **Local test fixtures (`fixtures/shop/`)** use the `demo.*` namespace (`demo.hello`, `demo.catalog`, `demo.shop`) targeting Forma Framework `1.0.0` (`runtime = "^1.0.0"`, SDK commit `0b2f3c309419ea5ead47d8eec51a27ebf7aeb620`, contract fingerprint `ad046f15d70cdcfa1028c1be59e0c8ca17897354c8ab6a79292c47a3414921cc`). They are never published as official packs and keep broken inputs out of default packages.

Run offline verification and produce the single-folder Windows handoff bundle with the pinned Forma 1.0.0 CLI:

```sh
python3 scripts/shop_scenarios.py verify-all --cli /path/to/forma --sdk /path/to/forma-sdk
python3 scripts/shop_scenarios.py package --cli /path/to/forma --output dist/05-shop-fixture --zip dist/05-shop-fixture.zip
lua tests/shop_behavior.lua
```

See [fixtures/shop/README.md](fixtures/shop/README.md) and [fixtures/shop/expected-messages.json](fixtures/shop/expected-messages.json) for all scenario scripts (`grant-permission`, `price-12`, `startup-failure`, `price-14`, `rapid-edits`, `remove-dependency`, `remove-permission`, `reset`, `teardown`) and expected runtime messages.

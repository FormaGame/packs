#!/usr/bin/env python3
"""Fixture mutation, offline verification, and portable Windows bundler for the 05 shop fixture.

Strict separation:
- Official forma.* packs remain untouched under resources/ and bundles/.
- Default packages under fixtures/shop/packages/ are never mutated and contain no broken inputs.
- Broken inputs (startup failure, removed dependency, etc.) are applied only to a working copy.
- Test-only operator permissions.json files are written only to an external --operator-dir
  selected by the operator, validated against SDK 1.0.0 permissions.schema.json rules.
"""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import tooling

SDK_VERSION = tooling.SDK_VERSION
SDK_COMMIT = tooling.SDK_COMMIT
SDK_DISTRIBUTION_COMMIT = tooling.SDK_COMMIT
SDK_FINGERPRINT = tooling.SDK_FINGERPRINT
CLI_COMMIT = tooling.CLI_COMMIT
FORMA_COMMIT = tooling.FORMA_COMMIT
ARTIFACT_NAME = "forma-shop-test-1.0.0"
PERMISSION_NAME = "demo.shop.view"
PERMISSION_PATTERN = re.compile(r"^[a-z][a-z0-9_]*([.][a-z][a-z0-9_]*)*$")

WP01_APIS = {
    "Log.Info", "Log.Warn", "Log.Error", "Log.Write",
    "Commands.Register", "Commands.Unregister", "Commands.Execute", "Commands.Suggest",
    "Resources.GetCurrent", "Resources.GetState", "Resources.IsRunning",
    "Resources.OnStart", "Resources.OnStop", "Resources.GetDependencies",
    "Events.On", "Events.Once", "Events.Off", "Events.Emit",
    "Exports.Register", "Exports.Unregister", "Exports.Call", "Exports.Has",
    "Timers.SetTimeout", "Timers.SetInterval", "Timers.Clear", "Timers.IsActive",
    "Config.Get", "Config.Has",
    "Permissions.Has",
    "Runtime.GetInfo", "Runtime.HasCapability",
    "Tasks.Cancel",
    "Localization.Get",
    "Debug.Trace",
}

API_CAPABILITY = {
    "Log.Info": "log",
    "Log.Warn": "log",
    "Log.Error": "log",
    "Log.Write": "log",
    "Commands.Register": "commands",
    "Commands.Unregister": "commands",
    "Commands.Execute": "commands",
    "Commands.Suggest": "commands",
    "Resources.GetCurrent": "resources",
    "Resources.GetState": "resources",
    "Resources.IsRunning": "resources",
    "Resources.OnStart": "resources",
    "Resources.OnStop": "resources",
    "Resources.GetDependencies": "resources",
    "Events.On": "events.subscribe",
    "Events.Once": "events.subscribe",
    "Events.Off": "events.subscribe",
    "Events.Emit": "events.emit",
    "Exports.Register": "exports.register",
    "Exports.Unregister": "exports.register",
    "Exports.Call": "exports.call",
    "Exports.Has": "exports.call",
    "Timers.SetTimeout": "timers",
    "Timers.SetInterval": "timers",
    "Timers.Clear": "timers",
    "Timers.IsActive": "timers",
    "Config.Get": "config.read",
    "Config.Has": "config.read",
    "Permissions.Has": "permissions.check",
    "Runtime.GetInfo": "runtime.read",
    "Runtime.HasCapability": "runtime.read",
    "Tasks.Cancel": "tasks",
    "Localization.Get": "localization.read",
    "Debug.Trace": "debug.trace",
}


def find_repo_root() -> Path:
    here = Path(__file__).resolve()
    for parent in here.parents:
        if (parent / "fixtures" / "shop" / "experience.toml").is_file():
            return parent
    return here.parents[1]


def find_fixture_source() -> Path:
    here = Path(__file__).resolve()
    for parent in here.parents:
        candidate = parent / "fixtures" / "shop"
        if (candidate / "experience.toml").is_file():
            return candidate
        if (parent / "experience" / "experience.toml").is_file():
            return parent / "experience"
    raise SystemExit("Could not locate shop fixture source directory.")


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> str:
    return sha256_bytes(path.read_bytes())


def write_lf(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    normalized = text.replace("\r\n", "\n").replace("\r", "\n")
    path.write_bytes(normalized.encode("utf-8"))


def write_json_atomic(path: Path, obj: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    payload = (json.dumps(obj, indent=2) + "\n").encode("utf-8")
    tmp = path.with_name(f".{path.name}.tmp.{os.getpid()}")
    tmp.write_bytes(payload)
    os.replace(tmp, path)


def validate_permissions_doc(doc: dict) -> None:
    """Validate against SDK 1.0.0 schemas/permissions.schema.json."""
    if not isinstance(doc, dict) or set(doc.keys()) != {"version", "allow", "deny"}:
        raise ValueError("permissions.json must contain exact keys: version, allow, deny")
    if type(doc["version"]) is not int or doc["version"] != 1:
        raise ValueError("permissions.json version must be integer 1")
    for field in ("allow", "deny"):
        arr = doc[field]
        if not isinstance(arr, list):
            raise ValueError(f"permissions.json {field} must be a list")
        if len(set(arr)) != len(arr):
            raise ValueError(f"permissions.json {field} contains duplicate entries")
        for item in arr:
            if not isinstance(item, str) or not PERMISSION_PATTERN.fullmatch(item):
                raise ValueError(f"Invalid permission name in {field}: {item!r}")


def resolve_cli(cli_arg: str) -> str:
    return tooling.resolve_trusted_cli(cli_arg, root_dir=find_repo_root())


def run_cli(cli: str, cwd: Path, *args: str, env_override: dict = None, expect_ok: bool = True) -> subprocess.CompletedProcess:
    env = dict(os.environ)
    if env_override:
        env.update(env_override)
    proc = subprocess.run(
        [cli, "--offline", *args],
        cwd=cwd,
        env=env,
        capture_output=True,
        text=True,
    )
    if expect_ok and proc.returncode != 0:
        raise RuntimeError(
            f"CLI command failed ({proc.returncode}) in {cwd}: forma --offline {' '.join(args)}\n"
            f"STDOUT:\n{proc.stdout}\nSTDERR:\n{proc.stderr}"
        )
    if not expect_ok and proc.returncode == 0:
        raise RuntimeError(
            f"CLI command unexpectedly succeeded in {cwd}: forma --offline {' '.join(args)}\n"
            f"STDOUT:\n{proc.stdout}"
        )
    return proc


def guard_not_repo_default(exp_dir: Path) -> None:
    """Prevent mutating the repository's default fixtures/shop source directory."""
    resolved = exp_dir.resolve()
    repo_default = (find_repo_root() / "fixtures" / "shop").resolve()
    if resolved == repo_default or repo_default in resolved.parents:
        raise SystemExit(
            f"Refusing to mutate default repository fixture directory: {resolved}\n"
            "Copy fixtures/shop to a working directory first (or use a packaged dist folder)."
        )


def render_catalog_lua(cap_price: int, boots_price: int = 25) -> str:
    return f"""-- Local test fixture quote provider (WP-01 standalone/first Shipping scope).
local prices = {{
    cap = {cap_price},
    boots = {boots_price}
}}

local registered = Forma.Exports.Register("quote", function(consumer, sku)
    if consumer ~= "demo.shop" then
        return {{
            success = false,
            code = "permission_denied",
            message = "Unknown consumer"
        }}
    end
    if type(sku) ~= "string" or sku == "" then
        return {{
            success = false,
            code = "invalid_arguments",
            message = "Expected item SKU"
        }}
    end
    local price = prices[sku]
    if price == nil then
        return {{
            success = false,
            code = "not_found",
            message = "Unknown product: " .. sku
        }}
    end
    return {{
        success = true,
        code = "ok",
        message = "",
        data = {{
            sku = sku,
            price = price
        }}
    }}
end)
assert(registered.success, registered.message)

assert(Forma.Resources.OnStart(function()
    Forma.Log.Info("Catalog started: cap=" .. tostring(prices.cap))
end).success)

assert(Forma.Resources.OnStop(function()
    Forma.Exports.Unregister("quote")
    Forma.Log.Info("Catalog stopped")
end).success)
"""


def render_catalog_startup_failure_lua() -> str:
    return """-- Intentional startup failure fixture (applied only in a working copy, never in defaults).
Forma.Log.Error("Triggering intentional catalog startup failure")
error("Intentional catalog startup failure")
"""


def render_shop_manifest(include_catalog_dep: bool = True) -> str:
    dep_block = '[dependencies]\n"demo.catalog" = "^1.0.0"\n' if include_catalog_dep else "[dependencies]\n"
    return f"""schema = 1

[package]
id = "demo.shop"
name = "Demo Shop"
type = "resource"
version = "1.0.0"
runtime = "^1.0.0"
capabilities = [
    "commands",
    "events.emit",
    "events.subscribe",
    "exports.call",
    "log",
    "permissions.check",
    "resources",
    "timers",
]

[scripts]
client = ["client/main.lua"]

{dep_block}"""


def render_experience_toml(direct_catalog: bool = False, include_catalog_source: bool = True) -> str:
    deps = ['"demo.hello" = "^1.0.0"', '"demo.shop" = "^1.0.0"']
    if direct_catalog:
        deps.insert(1, '"demo.catalog" = "^1.0.0"')
    sources = ['"demo.hello" = "packages/hello"']
    if include_catalog_source:
        sources.append('"demo.catalog" = "packages/catalog"')
    sources.append('"demo.shop" = "packages/shop"')
    return (
        "schema = 1\n\n"
        "[dependencies]\n"
        + "\n".join(deps)
        + "\n\n[sources]\n"
        + "\n".join(sources)
        + "\n"
    )


def sync_experience(exp_dir: Path, cli: str = None, env_override: dict = None, graph_changed: bool = False) -> dict:
    info = {"experience": str(exp_dir), "cliValidated": False}
    if not cli:
        return info
    cli_path = resolve_cli(cli)
    lock_exists = (exp_dir / "forma.lock").is_file()
    if not lock_exists:
        run_cli(cli_path, exp_dir, "install", env_override=env_override)
    elif graph_changed:
        # Graph/manifest mutation (dependency removal or full baseline reset):
        # re-resolve cleanly from local relative sources with a fresh deterministic lock.
        lock_file = exp_dir / "forma.lock"
        if lock_file.is_file():
            lock_file.unlink()
        shutil.rmtree(exp_dir / "resources", ignore_errors=True)
        run_cli(cli_path, exp_dir, "install", env_override=env_override)
    else:
        run_cli(cli_path, exp_dir, "dev", "--once", "--watch-only", env_override=env_override)
    run_cli(cli_path, exp_dir, "install", "--frozen", env_override=env_override)
    check = json.loads(run_cli(cli_path, exp_dir, "check", "--json", env_override=env_override).stdout)
    if not check.get("ok"):
        raise RuntimeError(f"forma check --json failed: {json.dumps(check)}")
    tree = run_cli(cli_path, exp_dir, "tree", env_override=env_override).stdout.strip()
    info.update({
        "cliValidated": True,
        "lockSha256": sha256_file(exp_dir / "forma.lock"),
        "tree": tree.splitlines(),
        "check": check,
    })
    return info


def cmd_grant_permission(args: argparse.Namespace) -> None:
    op_dir = Path(args.operator_dir).resolve()
    doc = {"version": 1, "allow": [PERMISSION_NAME], "deny": []}
    validate_permissions_doc(doc)
    target = op_dir / "permissions.json"
    write_json_atomic(target, doc)
    print(json.dumps({
        "scenario": "grant-permission",
        "path": str(target),
        "sha256": sha256_file(target),
        "document": doc,
        "expected": "Next /quote cap call succeeds when demo.catalog and demo.shop are running.",
    }, indent=2))


def cmd_remove_permission(args: argparse.Namespace) -> None:
    op_dir = Path(args.operator_dir).resolve()
    deny = [PERMISSION_NAME] if args.explicit_deny else []
    doc = {"version": 1, "allow": [], "deny": deny}
    validate_permissions_doc(doc)
    target = op_dir / "permissions.json"
    write_json_atomic(target, doc)
    print(json.dumps({
        "scenario": "remove-permission",
        "path": str(target),
        "sha256": sha256_file(target),
        "document": doc,
        "expected": {
            "command": "/quote cap",
            "success": False,
            "code": "permission_denied",
            "message": f"Access denied: missing {PERMISSION_NAME}",
        },
    }, indent=2))


def cmd_price(exp_dir: Path, price: int, scenario_name: str, cli: str = None) -> None:
    guard_not_repo_default(exp_dir)
    catalog_lua = exp_dir / "packages" / "catalog" / "client" / "main.lua"
    write_lf(catalog_lua, render_catalog_lua(price))
    result = sync_experience(exp_dir, cli)
    result.update({
        "scenario": scenario_name,
        "price": price,
        "catalogLuaSha256": sha256_file(catalog_lua),
        "expected": {
            "command": "/quote cap",
            "responseMessage": f"Quote: cap costs {price}",
            "displayLog": f"Quote displayed: cap costs {price}",
            "expiryLog": "Quote expired: cap",
            "expirations": 1,
        },
    })
    print(json.dumps(result, indent=2))


def cmd_startup_failure(args: argparse.Namespace) -> None:
    exp_dir = Path(args.experience).resolve()
    guard_not_repo_default(exp_dir)
    catalog_lua = exp_dir / "packages" / "catalog" / "client" / "main.lua"
    write_lf(catalog_lua, render_catalog_startup_failure_lua())
    result = sync_experience(exp_dir, args.cli)
    result.update({
        "scenario": "startup-failure",
        "catalogLuaSha256": sha256_file(catalog_lua),
        "expected": {
            "reloadFailure": "Intentional catalog startup failure",
            "liveReloadRollback": "Prior active generation (price 12) remains active and serves /quote cap = 12",
            "coldStart": "demo.catalog fails startup; /quote cap returns provider_stopped or dependency_failed",
        },
    })
    print(json.dumps(result, indent=2))


def cmd_rapid_edits(args: argparse.Namespace) -> None:
    exp_dir = Path(args.experience).resolve()
    guard_not_repo_default(exp_dir)
    catalog_lua = exp_dir / "packages" / "catalog" / "client" / "main.lua"
    first_price = args.first_price
    second_price = args.second_price
    write_lf(catalog_lua, render_catalog_lua(first_price))
    first_hash = sha256_file(catalog_lua)
    if args.delay_ms > 0:
        time.sleep(args.delay_ms / 1000.0)
    write_lf(catalog_lua, render_catalog_lua(second_price))
    second_hash = sha256_file(catalog_lua)
    assert first_hash != second_hash, "Rapid edit did not change catalog source"
    result = sync_experience(exp_dir, args.cli)
    installed_lua = exp_dir / "resources" / "demo.catalog" / "client" / "main.lua"
    if installed_lua.is_file():
        installed_text = installed_lua.read_text(encoding="utf-8")
        if f"cap = {second_price}," not in installed_text:
            raise RuntimeError("Installed demo.catalog does not reflect final rapid edit price")
        if f"cap = {first_price}," in installed_text:
            raise RuntimeError("Installed demo.catalog still contains intermediate rapid edit price")
    result.update({
        "scenario": "rapid-edits",
        "edits": [
            {"price": first_price, "sha256": first_hash},
            {"price": second_price, "sha256": second_hash},
        ],
        "delayMs": args.delay_ms,
        "expected": {
            "command": "/quote cap",
            "commands": 1,
            "responses": 1,
            "expirations": 1,
            "responseMessage": f"Quote: cap costs {second_price}",
            "displayLog": f"Quote displayed: cap costs {second_price}",
            "expiryLog": "Quote expired: cap",
            "forbiddenDisplayLog": f"Quote displayed: cap costs {first_price}",
        },
    })
    print(json.dumps(result, indent=2))


def cmd_remove_dependency(args: argparse.Namespace) -> None:
    exp_dir = Path(args.experience).resolve()
    guard_not_repo_default(exp_dir)
    mode = args.mode
    write_lf(exp_dir / "packages" / "shop" / "package.toml", render_shop_manifest(include_catalog_dep=False))
    if mode == "edge":
        write_lf(exp_dir / "experience.toml", render_experience_toml(direct_catalog=True, include_catalog_source=True))
        expected_code = "dependency_failed"
    else:
        write_lf(exp_dir / "experience.toml", render_experience_toml(direct_catalog=False, include_catalog_source=False))
        expected_code = "missing_resource"
    result = sync_experience(exp_dir, args.cli, graph_changed=True)
    result.update({
        "scenario": f"remove-dependency:{mode}",
        "mode": mode,
        "expected": {
            "command": "/quote cap",
            "success": False,
            "code": expected_code,
            "expirations": 0,
        },
    })
    print(json.dumps(result, indent=2))


def cmd_reset(args: argparse.Namespace) -> None:
    exp_dir = Path(args.experience).resolve()
    guard_not_repo_default(exp_dir)
    write_lf(exp_dir / "packages" / "catalog" / "client" / "main.lua", render_catalog_lua(10))
    write_lf(exp_dir / "packages" / "shop" / "package.toml", render_shop_manifest(include_catalog_dep=True))
    write_lf(exp_dir / "experience.toml", render_experience_toml(direct_catalog=False, include_catalog_source=True))
    result = sync_experience(exp_dir, args.cli, graph_changed=True)
    result.update({
        "scenario": "reset",
        "expected": {
            "restartLogs": [
                "Shop stopped",
                "Catalog stopped",
                "Catalog started: cap=10",
                "Shop started",
            ],
            "command": "/quote cap",
            "responseMessage": "Quote: cap costs 10",
            "displayLog": "Quote displayed: cap costs 10",
            "expiryLog": "Quote expired: cap",
            "expirations": 1,
        },
    })
    print(json.dumps(result, indent=2))


def cmd_teardown(args: argparse.Namespace) -> None:
    exp_dir = Path(args.experience).resolve()
    guard_not_repo_default(exp_dir)
    write_lf(exp_dir / "packages" / "catalog" / "client" / "main.lua", render_catalog_lua(10))
    write_lf(exp_dir / "packages" / "shop" / "package.toml", render_shop_manifest(include_catalog_dep=True))
    write_lf(exp_dir / "experience.toml", render_experience_toml(direct_catalog=False, include_catalog_source=True))
    result = sync_experience(exp_dir, args.cli, graph_changed=True)
    removed_perm = False
    if args.operator_dir:
        perm_file = Path(args.operator_dir).resolve() / "permissions.json"
        if perm_file.is_file():
            doc = json.loads(perm_file.read_text(encoding="utf-8"))
            validate_permissions_doc(doc)
            perm_file.unlink()
            removed_perm = True
    result.update({
        "scenario": "teardown",
        "removedOperatorPermissions": removed_perm,
        "expected": {
            "stopLogs": ["Shop stopped", "Catalog stopped", "demo.hello stopped cleanly"],
            "postStopExpirations": 0,
            "orphans": 0,
        },
    })
    print(json.dumps(result, indent=2))


def static_contract_audit(shop_src: Path, sdk_dir: Path = None) -> dict:
    """Verify every Forma.* call in fixture Lua sources is in WP-01 and backed by package.toml capabilities."""
    api_namespaces = None
    known_caps = None
    if sdk_dir:
        api_json = json.loads((sdk_dir / "schemas" / "api.json").read_text(encoding="utf-8"))
        api_namespaces = {
            ns: {fn["name"] for fn in funcs}
            for ns, funcs in api_json["namespaces"].items()
        }
        known_caps = set(json.loads((sdk_dir / "contract" / "v1" / "compatibility" / "capabilities.json").read_text(encoding="utf-8")))
        runtime_json = json.loads((sdk_dir / "compatibility" / "runtime.json").read_text(encoding="utf-8"))
        if runtime_json.get("fingerprint") != SDK_FINGERPRINT:
            raise RuntimeError(f"SDK fingerprint mismatch: {runtime_json.get('fingerprint')} != {SDK_FINGERPRINT}")

    call_re = re.compile(r"\bForma\.([A-Za-z_][A-Za-z0-9_]*)\.([A-Za-z_][A-Za-z0-9_]*)\b")
    cap_re = re.compile(r'capabilities\s*=\s*\[([^\]]*)\]', re.S)
    str_re = re.compile(r'"([^"]+)"')
    audit = {}
    for pkg_name in ("hello", "catalog", "shop"):
        pkg_dir = shop_src / "packages" / pkg_name
        manifest = (pkg_dir / "package.toml").read_text(encoding="utf-8")
        if 'runtime = "^1.0.0"' not in manifest:
            raise RuntimeError(f"{pkg_name}/package.toml missing runtime = \"^1.0.0\"")
        m = cap_re.search(manifest)
        if not m:
            raise RuntimeError(f"{pkg_name}/package.toml missing capabilities list")
        declared_caps = set(str_re.findall(m.group(1)))
        if known_caps is not None:
            unknown = declared_caps - known_caps
            if unknown:
                raise RuntimeError(f"{pkg_name} declares unknown capabilities: {sorted(unknown)}")
        used_calls = set()
        used_caps = set()
        for lua_file in sorted(pkg_dir.rglob("*.lua")):
            text = lua_file.read_text(encoding="utf-8")
            for ns, fn in call_re.findall(text):
                full = f"{ns}.{fn}"
                if full not in WP01_APIS:
                    raise RuntimeError(f"{lua_file} uses non-WP01 API: Forma.{full}")
                if api_namespaces is not None and fn not in api_namespaces.get(ns, set()):
                    raise RuntimeError(f"{lua_file} uses unknown SDK API: Forma.{full}")
                used_calls.add(full)
                used_caps.add(API_CAPABILITY[full])
        missing_caps = used_caps - declared_caps
        extra_caps = declared_caps - used_caps
        if missing_caps:
            raise RuntimeError(f"{pkg_name} uses APIs requiring undeclared capabilities: {sorted(missing_caps)}")
        if extra_caps:
            raise RuntimeError(f"{pkg_name} declares unused capabilities: {sorted(extra_caps)}")
        audit[pkg_name] = {
            "calls": sorted(used_calls),
            "capabilities": sorted(declared_caps),
        }
    return audit


def copy_clean_experience(src: Path, dst: Path) -> None:
    dst.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(src / "experience.toml", dst / "experience.toml")
    for pkg in ("hello", "catalog", "shop"):
        src_pkg = src / "packages" / pkg
        dst_pkg = dst / "packages" / pkg
        shutil.copytree(
            src_pkg,
            dst_pkg,
            ignore=shutil.ignore_patterns("dist", ".forma", ".DS_Store", "__pycache__"),
        )


def build_windows_bundle(src: Path, cli: str, out_dir: Path, overwrite: bool = False) -> dict:
    cli_path = resolve_cli(cli)
    out_dir = out_dir.resolve()
    if out_dir.exists():
        if not overwrite:
            raise SystemExit(f"Output directory already exists: {out_dir} (pass --overwrite to replace)")
        shutil.rmtree(out_dir)
    out_dir.mkdir(parents=True)

    exp_dir = out_dir / "experience"
    copy_clean_experience(src, exp_dir)

    with tempfile.TemporaryDirectory(prefix="forma-pack-data-") as tmp_data:
        env = {"FORMA_DATA_DIR": str(Path(tmp_data) / "data")}
        archives_dir = out_dir / "archives"
        archives_dir.mkdir()
        archive_hashes = {}

        # Build & inspect deterministic full + split archives for all three demo packages.
        for pkg in ("hello", "catalog", "shop"):
            with tempfile.TemporaryDirectory(prefix=f"pkg-{pkg}-") as stage:
                pkg_stage = Path(stage) / pkg
                shutil.copytree(exp_dir / "packages" / pkg, pkg_stage)
                run_cli(cli_path, pkg_stage, "validate", env_override=env)
                run_cli(cli_path, pkg_stage, "build", "--split", env_override=env)
                first = {p.name: p.read_bytes() for p in sorted((pkg_stage / "dist").glob("*.forma"))}
                if len(first) != 3:
                    raise RuntimeError(f"Expected 3 archives (full, client, server) for {pkg}, got {len(first)}")
                for name in first:
                    run_cli(cli_path, pkg_stage, "inspect", str(pkg_stage / "dist" / name), env_override=env)
                # Rebuild and confirm byte-for-byte determinism.
                shutil.rmtree(pkg_stage / "dist")
                run_cli(cli_path, pkg_stage, "build", "--split", env_override=env)
                second = {p.name: p.read_bytes() for p in sorted((pkg_stage / "dist").glob("*.forma"))}
                if first != second:
                    raise RuntimeError(f"Non-deterministic archive build detected for {pkg}")
                for name, data in sorted(first.items()):
                    dest = archives_dir / name
                    dest.write_bytes(data)
                    archive_hashes[f"archives/{name}"] = sha256_bytes(data)

        # Install local experience offline, verify frozen lock and Lua 5.4 check.
        run_cli(cli_path, exp_dir, "install", env_override=env)
        lock_bytes = (exp_dir / "forma.lock").read_bytes()
        if str(out_dir).encode() in lock_bytes or out_dir.as_posix().encode() in lock_bytes:
            raise RuntimeError("forma.lock contains absolute host path")
        run_cli(cli_path, exp_dir, "install", "--frozen", env_override=env)
        check = json.loads(run_cli(cli_path, exp_dir, "check", "--json", env_override=env).stdout)
        if not check.get("ok"):
            raise RuntimeError(f"Packaged experience failed forma check --json: {check}")
        tree = run_cli(cli_path, exp_dir, "tree", env_override=env).stdout.strip()
        shutil.rmtree(exp_dir / ".forma", ignore_errors=True)

    # Copy helper scripts, expected messages, Lua behavioral test, provenance, and Windows runbook.
    repo_root = find_repo_root()
    scripts_out = out_dir / "scripts"
    scripts_out.mkdir()
    shutil.copyfile(Path(__file__).resolve(), scripts_out / "shop_scenarios.py")
    shutil.copyfile(Path(__file__).resolve().with_name("tooling.py"), scripts_out / "tooling.py")
    for script_name in ("shop-test.ps1", "run_windows_scenarios.ps1"):
        ps1 = repo_root / "scripts" / script_name
        if ps1.is_file():
            shutil.copyfile(ps1, scripts_out / script_name)
    shutil.copyfile(src / "expected-messages.json", out_dir / "expected-messages.json")
    lua_test = repo_root / "tests" / "shop_behavior.lua"
    if lua_test.is_file():
        (out_dir / "tests").mkdir()
        shutil.copyfile(lua_test, out_dir / "tests" / "shop_behavior.lua")

    provenance = {
        "schema": 1,
        "artifact": ARTIFACT_NAME,
        "official_pack": False,
        "release_authorized": False,
        "runtime_integration": "pending_prompt_06",
        "reviewed_revisions": {
            "cli": CLI_COMMIT,
            "sdk": SDK_COMMIT,
            "sdk_distribution": SDK_DISTRIBUTION_COMMIT,
            "sdk_fingerprint": SDK_FINGERPRINT,
            "forma": FORMA_COMMIT,
        },
        "packages": ["demo.hello", "demo.catalog", "demo.shop"],
        "lock_sha256": sha256_bytes(lock_bytes),
        "archives": archive_hashes,
    }
    write_lf(out_dir / "provenance.json", json.dumps(provenance, indent=2) + "\n")

    runbook = render_windows_runbook()
    write_lf(out_dir / "WINDOWS_RUNBOOK.md", runbook)

    # Write deterministic checksums.sha256 sorted by POSIX path across all OSes.
    checksum_lines = []
    for file_path in sorted(
        (p for p in out_dir.rglob("*") if p.is_file() and p.name != "checksums.sha256"),
        key=lambda p: p.relative_to(out_dir).as_posix(),
    ):
        rel = file_path.relative_to(out_dir).as_posix()
        checksum_lines.append(f"{sha256_file(file_path)}  {rel}")
    write_lf(out_dir / "checksums.sha256", "\n".join(checksum_lines) + "\n")

    return {
        "output": str(out_dir),
        "tree": tree.splitlines(),
        "lockSha256": sha256_bytes(lock_bytes),
        "archives": archive_hashes,
        "checksumsSha256": sha256_file(out_dir / "checksums.sha256"),
        "fileCount": len(checksum_lines),
    }


def render_windows_runbook() -> str:
    return f"""# Windows Verification Runbook — `{ARTIFACT_NAME}`

- **Scope:** Local Framework `1.0.0` two-resource shop test experience (`demo.hello`, `demo.catalog`, `demo.shop`). **Not a published official `forma.*` pack and not a production release.**
- **Reviewed revisions:**
  - CLI: `{CLI_COMMIT}`
  - SDK: `{SDK_COMMIT}` (distribution `{SDK_DISTRIBUTION_COMMIT}`, contract fingerprint `{SDK_FINGERPRINT}`)
  - Unreal runtime (`FormaGame/forma`): `{FORMA_COMMIT}`
- **Boundary:** Automated checks in CI verify offline packaging, manifests, lockfiles, checksums, and Lua mock behavior. Actual Unreal runtime integration is verified separately in **Prompt 06** using this bundle on Windows.
- **Safety:** Never hand-edit JSON operator files, never modify normal player permissions (`%APPDATA%` / `%LOCALAPPDATA%`), and never grant resources capabilities they have not requested.

## Prerequisites on Windows

1. Extract `{ARTIFACT_NAME}` to a dedicated folder outside any game installation (for example `C:\\Work\\{ARTIFACT_NAME}`).
2. Verify bundle checksums in a standard (non-elevated) PowerShell window:
```powershell
cd C:\\Work\\{ARTIFACT_NAME}
Get-Content checksums.sha256 | ForEach-Object {{
    $expected, $rel = $_ -split '  ', 2
    $actual = (Get-FileHash -Algorithm SHA256 $rel).Hash.ToLowerInvariant()
    if ($actual -ne $expected) {{ throw "Checksum mismatch: $rel" }}
}}
Write-Host "All bundle checksums verified."
```
3. Place the reviewed Forma `1.0.0` CLI (`forma.exe` from CLI artifact `forma-framework-1.0.0-win64-internal`) at an explicit trusted location (e.g. `C:\\FormaKit\\forma.exe`; all scripts refuse bare `forma.exe` from global `PATH`) and register the reviewed packaged Forma Windows client (`{FORMA_COMMIT}`):
```powershell
C:\\FormaKit\\forma.exe client register "C:\\Path\\To\\Packaged\\Windows"
C:\\FormaKit\\forma.exe client list
```
4. Optional: if `lua.exe` (Lua 5.4) is installed, run the offline behavioral mock suite:
```powershell
lua.exe tests\\shop_behavior.lua
```

## Step 0 — Isolated Setup (No Mutation of Pristine Bundle or User Profile)

```powershell
powershell -ExecutionPolicy Bypass -File scripts\\shop-test.ps1 -Action setup -WorkDir C:\\Work\\forma-shop-work -Cli C:\\FormaKit\\forma.exe
```

This creates an isolated working copy (`C:\\Work\\forma-shop-work\\experience`), an isolated operator permissions directory (`C:\\Work\\forma-shop-work\\operator`), and an isolated `FORMA_DATA_DIR` (`C:\\Work\\forma-shop-work\\forma-data`), then verifies `install --frozen`, `tree`, and `check --json`.

Expected `forma tree`:
```text
demo.catalog@1.0.0
demo.hello@1.0.0 [direct]
demo.shop@1.0.0 [direct] -> demo.catalog
```

## Step 1 — Starter Smoke Path (`/hello`) & Default Denial (`/quote cap`)

1. Launch Forma in Developer Mode against `C:\\Work\\forma-shop-work\\experience` (using isolated operator root `C:\\Work\\forma-shop-work\\operator`) and approve the requested capabilities in the native consent dialog.
2. Confirm startup logs:
   - `Hello from demo.hello`
   - `Catalog started: cap=10`
   - `Shop started`
3. Run `/hello`:
   - Expected response: `success = true`, `code = "ok"`, `message = "Greeted"`
   - Expected log: `Welcome to Forma!`
4. Run `/quote cap` **before** granting `demo.shop.view`:
   - Expected response: `success = false`, `code = "permission_denied"`, `message = "Access denied: missing demo.shop.view"`
   - Expected logs: no `Quote displayed:` and no `Quote expired:`

## Step 2 — Grant Isolated Test Permission & Baseline Quotes (`/quote cap`, `/quote boots`)

```powershell
powershell -ExecutionPolicy Bypass -File scripts\\shop-test.ps1 -Action grant-permission -WorkDir C:\\Work\\forma-shop-work
```

1. Run `/quote cap`:
   - Expected response: `Quote: cap costs 10` (`data.sku = "cap"`, `data.price = 10`, `data.expiresMs = 1000`)
   - Expected display log (once): `Quote displayed: cap costs 10`
   - Expected expiration log (once after 1000 ms): `Quote expired: cap`
2. Run `/quote boots`:
   - Expected response: `Quote: boots costs 25` (`data.sku = "boots"`, `data.price = 25`, `data.expiresMs = 1000`)
   - Expected display log (once): `Quote displayed: boots costs 25`
   - Expected expiration log (once after 1000 ms): `Quote expired: boots`

## Step 3 — Price Change 10 -> 12

```powershell
powershell -ExecutionPolicy Bypass -File scripts\\shop-test.ps1 -Action price-12 -WorkDir C:\\Work\\forma-shop-work -Cli C:\\FormaKit\\forma.exe
```

Reload `demo.catalog` (pass `-SkipCliSync` when `forma dev` is watching live), then run `/quote cap` and `/quote boots`:
- `/quote cap` -> `Quote: cap costs 12`, 1 display log, 1 expiration log (`Quote expired: cap`).
- `/quote boots` -> `Quote: boots costs 25`, 1 display log, 1 expiration log (`Quote expired: boots`).

## Step 4 — Deliberate Startup Failure (Retains Previous Working Implementation)

```powershell
powershell -ExecutionPolicy Bypass -File scripts\\shop-test.ps1 -Action startup-failure -WorkDir C:\\Work\\forma-shop-work -Cli C:\\FormaKit\\forma.exe
```

- **During live reload:** Reload fails with `Intentional catalog startup failure`; atomic rollback retains the prior working generation (price `12`). Running `/quote cap` still returns `Quote: cap costs 12`.
- **On cold start:** `demo.catalog` enters `failed` state; `/quote cap` returns `provider_stopped` or `dependency_failed` with zero quotes displayed and zero timers scheduled.

## Step 5 — Correction to 14

```powershell
powershell -ExecutionPolicy Bypass -File scripts\\shop-test.ps1 -Action price-14 -WorkDir C:\\Work\\forma-shop-work -Cli C:\\FormaKit\\forma.exe
```

Reload `demo.catalog` and run `/quote cap`:
- Expected response: `Quote: cap costs 14`
- Expected display log (once): `Quote displayed: cap costs 14`
- Expected expiration log (once): `Quote expired: cap`

## Step 6 — Two Rapid Edits (15 -> 16) · One Command, One Response, One Expiration

```powershell
powershell -ExecutionPolicy Bypass -File scripts\\shop-test.ps1 -Action rapid-edits -WorkDir C:\\Work\\forma-shop-work -Cli C:\\FormaKit\\forma.exe -DelayMs 25
```

After reload settles, run `/quote cap` **once** and wait 2 seconds:
- Expected commands executed: **1**
- Expected responses returned: **1** (`Quote: cap costs 16`)
- Expected display logs: **1** (`Quote displayed: cap costs 16`; never `cap costs 15`)
- Expected expiration logs: **1** (`Quote expired: cap`; never double-fired)

## Step 7 — Dependency Removal

```powershell
powershell -ExecutionPolicy Bypass -File scripts\\shop-test.ps1 -Action remove-dependency -WorkDir C:\\Work\\forma-shop-work -Cli C:\\FormaKit\\forma.exe -Mode edge
```

Reload or relaunch `experience`, then run `/quote cap`:
- Expected response: `success = false`, `code = "dependency_failed"` (even though `demo.catalog` is installed, `demo.shop` no longer declares a direct dependency on it).
- Optional absent-provider variant (`-Mode absent`): returns `code = "missing_resource"`.

## Step 8 — Permission Revocation

Restore baseline (`demo.catalog` dependency restored, price 10), then revoke the isolated test permission:
```powershell
powershell -ExecutionPolicy Bypass -File scripts\\shop-test.ps1 -Action reset -WorkDir C:\\Work\\forma-shop-work -Cli C:\\FormaKit\\forma.exe
powershell -ExecutionPolicy Bypass -File scripts\\shop-test.ps1 -Action revoke-permission -WorkDir C:\\Work\\forma-shop-work
```

Run `/quote cap`:
- Expected response: `success = false`, `code = "permission_denied"`, `message = "Access denied: missing demo.shop.view"`
- Expected display logs: `0`, expected expiration logs: `0`.

## Step 9 — Restart, Teardown & Isolated Cleanup

1. Re-grant permission (`-Action grant-permission`), run `/quote cap` (returns `Quote: cap costs 10`), and restart resources:
   - Expected stop/start logs: `Shop stopped`, `Catalog stopped`, `Catalog started: cap=10`, `Shop started`.
   - Run `/quote cap` once after restart -> **1** response (`Quote: cap costs 10`), **1** display log, **1** expiration log.
2. Run `/quote cap` and stop the experience within 500 ms (before the 1000 ms timer fires):
   - Expected stop logs: `Shop stopped`, `Catalog stopped`, `demo.hello stopped cleanly`.
   - Expected post-stop expiration logs after waiting 2 seconds: **0** (timer cancelled cleanly in `OnStop`).
3. Remove isolated test permissions and clean up the working directory:
```powershell
powershell -ExecutionPolicy Bypass -File scripts\\shop-test.ps1 -Action cleanup -WorkDir C:\\Work\\forma-shop-work -Cli C:\\FormaKit\\forma.exe -RemoveWorkDir
```

## Guided Interactive PowerShell Driver

Step through all scenarios interactively with:
```powershell
powershell -ExecutionPolicy Bypass -File scripts\\run_windows_scenarios.ps1 -Cli C:\\FormaKit\\forma.exe -WorkDir C:\\Work\\forma-shop-work
```

Or run the automated offline-only verification of all PowerShell mutations without launching Unreal:
```powershell
powershell -ExecutionPolicy Bypass -File scripts\\shop-test.ps1 -Action verify-offline -Cli C:\\FormaKit\\forma.exe
```
"""


def cmd_package(args: argparse.Namespace) -> None:
    src = find_fixture_source()
    summary = build_windows_bundle(src, args.cli, Path(args.output), overwrite=args.overwrite)
    if args.zip:
        zip_path = Path(args.zip).resolve()
        zip_path.parent.mkdir(parents=True, exist_ok=True)
        out_root = Path(args.output).resolve()
        with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            for file_path in sorted(p for p in out_root.rglob("*") if p.is_file()):
                rel = f"{ARTIFACT_NAME}/{file_path.relative_to(out_root).as_posix()}"
                zi = zipfile.ZipInfo(rel, date_time=(1980, 1, 1, 0, 0, 0))
                zi.compress_type = zipfile.ZIP_DEFLATED
                zi.external_attr = 0o100644 << 16
                zf.writestr(zi, file_path.read_bytes())
        summary["zip"] = str(zip_path)
        summary["zipSha256"] = sha256_file(zip_path)
    print(json.dumps(summary, indent=2))


def cmd_verify_all(args: argparse.Namespace) -> None:
    src = find_fixture_source()
    cli_path = resolve_cli(args.cli)
    sdk_dir = Path(args.sdk).resolve() if args.sdk else None

    # 1. Static WP-01 API + capability parity audit on default sources.
    audit = static_contract_audit(src, sdk_dir=sdk_dir)

    # 2. Verify no broken inputs or secrets exist in default fixture sources.
    catalog_default = (src / "packages" / "catalog" / "client" / "main.lua").read_text(encoding="utf-8")
    assert "cap = 10," in catalog_default, "Default catalog price must be 10"
    assert "boots = 25" in catalog_default, "Default catalog boots price must be 25"
    assert "Intentional catalog startup failure" not in catalog_default, "Broken input leaked into default catalog"
    assert not any(src.rglob("permissions.json")), "Operator permissions.json must never exist in default fixture"
    assert not any(src.rglob("security.json")), "Operator security.json must never exist in default fixture"

    with tempfile.TemporaryDirectory(prefix="forma-shop-verify-") as tmp:
        tmp_root = Path(tmp).resolve()
        env = {"FORMA_DATA_DIR": str(tmp_root / "data")}

        # 3. Optional SDK install + link + strict API check in isolated FORMA_DATA_DIR.
        sdk_linked = False
        if sdk_dir:
            run_cli(cli_path, tmp_root, "sdk", "install", "--path", str(sdk_dir), env_override=env)
            sdk_linked = True

        # 4. Build, inspect, and verify determinism for full + split projections.
        archive_digests = {}
        for pkg in ("hello", "catalog", "shop"):
            pkg_dir = tmp_root / "pkgs" / pkg
            shutil.copytree(src / "packages" / pkg, pkg_dir)
            run_cli(cli_path, pkg_dir, "validate", env_override=env)
            if sdk_linked:
                run_cli(cli_path, pkg_dir, "sdk", "link", env_override=env)
            check = json.loads(run_cli(cli_path, pkg_dir, "check", "--json", env_override=env).stdout)
            if not check.get("ok"):
                raise RuntimeError(f"Package {pkg} check failed: {check}")
            api_warnings = [c for c in check["checks"] if c["check"] == "api" and c["status"] != "pass"]
            if api_warnings:
                raise RuntimeError(f"Package {pkg} reported SDK API warnings: {api_warnings}")
            run_cli(cli_path, pkg_dir, "build", "--split", env_override=env)
            first = {p.name: p.read_bytes() for p in sorted((pkg_dir / "dist").glob("*.forma"))}
            assert len(first) == 3, f"Expected 3 split archives for {pkg}"
            for name in first:
                run_cli(cli_path, pkg_dir, "inspect", str(pkg_dir / "dist" / name), env_override=env)
            shutil.rmtree(pkg_dir / "dist")
            run_cli(cli_path, pkg_dir, "build", "--split", env_override=env)
            second = {p.name: p.read_bytes() for p in sorted((pkg_dir / "dist").glob("*.forma"))}
            assert first == second, f"Non-deterministic archive for {pkg}"
            for name, data in sorted(first.items()):
                archive_digests[name] = sha256_bytes(data)

        # 5. Offline install, deterministic lock, relocation test.
        exp_work = tmp_root / "Shop Experience"
        copy_clean_experience(src, exp_work)
        run_cli(cli_path, exp_work, "install", env_override=env)
        lock1 = (exp_work / "forma.lock").read_bytes()
        assert str(tmp_root).encode() not in lock1 and tmp_root.as_posix().encode() not in lock1, (
            "Absolute path leaked into forma.lock"
        )
        tree1 = run_cli(cli_path, exp_work, "tree", env_override=env).stdout
        assert "demo.hello@1.0.0 [direct]" in tree1
        assert "demo.shop@1.0.0 [direct] -> demo.catalog" in tree1
        assert "demo.catalog@1.0.0" in tree1
        assert {p.name for p in (exp_work / "resources").iterdir()} == {"demo.hello", "demo.catalog", "demo.shop"}
        if sdk_linked:
            run_cli(cli_path, exp_work, "sdk", "link", env_override=env)
        check1 = json.loads(run_cli(cli_path, exp_work, "check", "--json", env_override=env).stdout)
        assert check1["ok"], f"Experience check failed: {check1}"
        assert not [c for c in check1["checks"] if c["check"] == "api" and c["status"] != "pass"]

        moved = exp_work.rename(tmp_root / "Relocated Shop Experience")
        run_cli(cli_path, moved, "install", "--frozen", env_override=env)
        assert run_cli(cli_path, moved, "tree", env_override=env).stdout == tree1
        assert (moved / "forma.lock").read_bytes() == lock1

        # 5b. Verify resource checksum tamper rejection in a disposable copy.
        tamper_copy = tmp_root / "Tamper Check"
        shutil.copytree(moved, tamper_copy)
        write_lf(tamper_copy / "resources" / "demo.catalog" / "client" / "main.lua", "-- tampered\n")
        run_cli(cli_path, tamper_copy, "install", "--frozen", env_override=env, expect_ok=False)
        tamper_check = json.loads(
            run_cli(cli_path, tamper_copy, "check", "--json", env_override=env, expect_ok=False).stdout
        )
        assert tamper_check.get("ok") is False, "Expected forma check --json to reject tampered resource"
        checksum_tamper_rejected = True

        # 6. Exercise every scenario mutation and operator permission fixture.
        op_dir = tmp_root / "operator-settings"
        scenario_locks = {}

        # Permission grant & removal validation
        grant_doc = {"version": 1, "allow": [PERMISSION_NAME], "deny": []}
        validate_permissions_doc(grant_doc)
        write_json_atomic(op_dir / "permissions.json", grant_doc)

        # Price 12
        write_lf(moved / "packages" / "catalog" / "client" / "main.lua", render_catalog_lua(12))
        s12 = sync_experience(moved, cli_path, env_override=env)
        assert s12["lockSha256"] != sha256_bytes(lock1)
        scenario_locks["price-12"] = s12["lockSha256"]

        # Startup failure
        write_lf(moved / "packages" / "catalog" / "client" / "main.lua", render_catalog_startup_failure_lua())
        sfail = sync_experience(moved, cli_path, env_override=env)
        scenario_locks["startup-failure"] = sfail["lockSha256"]

        # Price 14
        write_lf(moved / "packages" / "catalog" / "client" / "main.lua", render_catalog_lua(14))
        s14 = sync_experience(moved, cli_path, env_override=env)
        scenario_locks["price-14"] = s14["lockSha256"]

        # Two rapid edits (15 -> 16)
        write_lf(moved / "packages" / "catalog" / "client" / "main.lua", render_catalog_lua(15))
        time.sleep(0.01)
        write_lf(moved / "packages" / "catalog" / "client" / "main.lua", render_catalog_lua(16))
        srapid = sync_experience(moved, cli_path, env_override=env)
        installed_cat = (moved / "resources" / "demo.catalog" / "client" / "main.lua").read_text(encoding="utf-8")
        assert "cap = 16," in installed_cat and "cap = 15," not in installed_cat
        scenario_locks["rapid-edits"] = srapid["lockSha256"]

        # Dependency removal (edge mode -> demo.catalog stays installed, direct edge removed)
        write_lf(moved / "packages" / "shop" / "package.toml", render_shop_manifest(include_catalog_dep=False))
        write_lf(moved / "experience.toml", render_experience_toml(direct_catalog=True, include_catalog_source=True))
        sdep_edge = sync_experience(moved, cli_path, env_override=env, graph_changed=True)
        assert "demo.shop@1.0.0 [direct]" in sdep_edge["tree"]
        assert "demo.catalog@1.0.0 [direct]" in sdep_edge["tree"]
        assert not any("demo.shop@1.0.0 [direct] ->" in line for line in sdep_edge["tree"])
        scenario_locks["remove-dependency-edge"] = sdep_edge["lockSha256"]

        # Dependency removal (absent mode -> demo.catalog uninstalled)
        write_lf(moved / "experience.toml", render_experience_toml(direct_catalog=False, include_catalog_source=False))
        sdep_absent = sync_experience(moved, cli_path, env_override=env, graph_changed=True)
        assert {p.name for p in (moved / "resources").iterdir()} == {"demo.hello", "demo.shop"}
        scenario_locks["remove-dependency-absent"] = sdep_absent["lockSha256"]

        # Permission removal
        revoke_doc = {"version": 1, "allow": [], "deny": [PERMISSION_NAME]}
        validate_permissions_doc(revoke_doc)
        write_json_atomic(op_dir / "permissions.json", revoke_doc)

        # Reset & teardown -> lock must match original baseline byte for byte!
        write_lf(moved / "packages" / "catalog" / "client" / "main.lua", render_catalog_lua(10))
        write_lf(moved / "packages" / "shop" / "package.toml", render_shop_manifest(include_catalog_dep=True))
        write_lf(moved / "experience.toml", render_experience_toml(direct_catalog=False, include_catalog_source=True))
        sreset = sync_experience(moved, cli_path, env_override=env, graph_changed=True)
        assert sreset["lockSha256"] == sha256_bytes(lock1), "Reset did not reproduce deterministic baseline lock"
        (op_dir / "permissions.json").unlink()
        assert not (op_dir / "permissions.json").exists()

        # 7. Check Lua behavioral test file syntax via CLI built-in Lua 5.4 parser if present.
        lua_test = find_repo_root() / "tests" / "shop_behavior.lua"
        lua_syntax_checked = False
        if lua_test.is_file():
            # Wrap in a temporary package so forma check runs its built-in Lua 5.4 parser.
            syntax_pkg = tmp_root / "syntax-check"
            (syntax_pkg / "client").mkdir(parents=True)
            shutil.copyfile(lua_test, syntax_pkg / "client" / "main.lua")
            write_lf(
                syntax_pkg / "package.toml",
                'schema = 1\n[package]\nid = "demo.syntax-check"\nname = "Syntax Check"\ntype = "resource"\nversion = "1.0.0"\nruntime = "^1.0.0"\ncapabilities = ["log"]\n[scripts]\nclient = ["client/main.lua"]\n[dependencies]\n',
            )
            syn = json.loads(run_cli(cli_path, syntax_pkg, "check", "--json", env_override=env).stdout)
            if not syn.get("ok"):
                raise RuntimeError(f"tests/shop_behavior.lua failed Lua 5.4 syntax check: {syn}")
            lua_syntax_checked = True

    print(json.dumps({
        "ok": True,
        "sdkVersion": SDK_VERSION,
        "sdkCommit": SDK_COMMIT,
        "sdkDistributionCommit": SDK_DISTRIBUTION_COMMIT,
        "sdkFingerprint": SDK_FINGERPRINT,
        "cliCommit": CLI_COMMIT,
        "formaCommit": FORMA_COMMIT,
        "sdkLinkedCheck": sdk_linked,
        "luaTestSyntaxChecked": lua_syntax_checked,
        "checksumTamperRejected": checksum_tamper_rejected,
        "baselineLockSha256": sha256_bytes(lock1),
        "archives": archive_digests,
        "scenarioLocks": scenario_locks,
        "contractAudit": audit,
    }, indent=2))


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(description="05 · First two-resource shop fixture scenario & verification tool")
    sub = p.add_subparsers(dest="command", required=True)

    gp = sub.add_parser("grant-permission", help="Write test-only operator permissions.json allowing demo.shop.view")
    gp.add_argument("--operator-dir", required=True)
    gp.set_defaults(func=cmd_grant_permission)

    rp = sub.add_parser("remove-permission", help="Remove demo.shop.view from operator permissions.json")
    rp.add_argument("--operator-dir", required=True)
    rp.add_argument("--explicit-deny", action="store_true")
    rp.set_defaults(func=cmd_remove_permission)

    p12 = sub.add_parser("price-12", help="Mutate demo.catalog cap price from 10 to 12")
    p12.add_argument("--experience", required=True)
    p12.add_argument("--cli")
    p12.set_defaults(func=lambda a: cmd_price(Path(a.experience).resolve(), 12, "price-12", a.cli))

    sf = sub.add_parser("startup-failure", help="Inject intentional startup failure into demo.catalog")
    sf.add_argument("--experience", required=True)
    sf.add_argument("--cli")
    sf.set_defaults(func=cmd_startup_failure)

    p14 = sub.add_parser("price-14", help="Correct demo.catalog cap price to 14")
    p14.add_argument("--experience", required=True)
    p14.add_argument("--cli")
    p14.set_defaults(func=lambda a: cmd_price(Path(a.experience).resolve(), 14, "price-14", a.cli))

    re_cmd = sub.add_parser("rapid-edits", help="Perform two rapid edits (15 -> 16) on demo.catalog")
    re_cmd.add_argument("--experience", required=True)
    re_cmd.add_argument("--cli")
    re_cmd.add_argument("--first-price", type=int, default=15)
    re_cmd.add_argument("--second-price", type=int, default=16)
    re_cmd.add_argument("--delay-ms", type=int, default=25)
    re_cmd.set_defaults(func=cmd_rapid_edits)

    rd = sub.add_parser("remove-dependency", help="Remove direct demo.catalog dependency from demo.shop")
    rd.add_argument("--experience", required=True)
    rd.add_argument("--cli")
    rd.add_argument("--mode", choices=["edge", "absent"], default="edge")
    rd.set_defaults(func=cmd_remove_dependency)

    rs = sub.add_parser("reset", help="Restore baseline cap=10 and direct dependency for restart")
    rs.add_argument("--experience", required=True)
    rs.add_argument("--cli")
    rs.set_defaults(func=cmd_reset)

    td = sub.add_parser("teardown", help="Restore baseline and remove test-only operator permissions.json")
    td.add_argument("--experience", required=True)
    td.add_argument("--operator-dir")
    td.add_argument("--cli")
    td.set_defaults(func=cmd_teardown)

    pkg = sub.add_parser("package", help="Build a single portable Windows handoff folder (and optional zip)")
    pkg.add_argument("--cli", default=None)
    pkg.add_argument("--output", required=True)
    pkg.add_argument("--zip")
    pkg.add_argument("--overwrite", action="store_true")
    pkg.set_defaults(func=cmd_package)

    va = sub.add_parser("verify-all", help="Run full offline verification of packages, lock, relocation, and all scenarios")
    va.add_argument("--cli", default=None)
    va.add_argument("--sdk")
    va.set_defaults(func=cmd_verify_all)

    return p


if __name__ == "__main__":
    parser = build_parser()
    parsed = parser.parse_args()
    parsed.func(parsed)

#!/usr/bin/env python3
"""Forma Framework 1.0.0 (09D) declarative recipe validator, settings engine, index builder, and deployer.

Provides declarative, zero-shell-script provisioning and verification for official recipes:
- forma.base   (minimal private Greybox server, zero custom user scripts)
- forma.empty  (minimal supported blank creator deployment with client & server entry points)
- forma.voting (complete reference multiplayer voting experience with 09D package settings)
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
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import tooling
import voting_fixture as vf

ARTIFACT_NAME = "forma-recipes-1.0.0"
EMPTY_SHA256 = hashlib.sha256(b"").hexdigest()

RECIPE_CATALOG = (
    {
        "id": "forma.base",
        "dir": "forma.base",
        "supportedExecutionModes": ["dedicated"],
        "packageSources": {},
        "settings": {},
        "operatorDir": None,
    },
    {
        "id": "forma.empty",
        "dir": "forma.empty",
        "supportedExecutionModes": ["dedicated", "standalone"],
        "packageSources": {"forma.empty": "packages/forma.empty"},
        "settings": {},
        "operatorDir": "recipes/forma.empty/operator",
    },
    {
        "id": "forma.voting",
        "dir": "forma.voting",
        "supportedExecutionModes": ["dedicated"],
        "packageSources": {"demo.voting": "fixtures/voting/experience/packages/voting"},
        "settings": {"demo.voting": "recipes/forma.voting/settings/demo.voting.settings.json"},
        "operatorDir": "fixtures/voting/operator",
    },
)

ID_RE = re.compile(r"^[a-z0-9]+(-+[a-z0-9]+)*([.][a-z0-9]+(-+[a-z0-9]+)*)+$")
KEY_RE = re.compile(r"^[a-z][a-z0-9_]*(?:\.[a-z][a-z0-9_]*)*$")
SEMVER_RE = re.compile(r"^(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$")
HEX64_RE = re.compile(r"^[a-f0-9]{64}$")
MAP_RE = re.compile(r"^/Game/(?:[A-Za-z0-9_]+/)*[A-Za-z0-9_]+$")
PROFILE_SLUG_RE = re.compile(r"^[a-z][a-z0-9_-]*$")
CAP_RE = re.compile(r"^[a-z]+(?:\.[a-z]+)*$")


def find_repo_root() -> Path:
    here = Path(__file__).resolve()
    for parent in here.parents:
        if (parent / "recipes" / "forma.base" / "recipe.json").is_file():
            return parent
    return here.parents[1]


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> str:
    return sha256_bytes(path.read_bytes())


def load_strict_json(path: Path) -> dict:
    raw = path.read_bytes()
    if raw.startswith(b"\xef\xbb\xbf"):
        raise ValueError(f"UTF-8 BOM forbidden in {path}")
    if len(raw) > 4 * 1024 * 1024:
        raise ValueError(f"JSON file exceeds 4 MiB limit: {path}")

    def no_dups(pairs):
        out = {}
        for k, v in pairs:
            if k in out:
                raise ValueError(f"Duplicate JSON key {k!r} in {path}")
            out[k] = v
        return out

    doc = json.loads(raw.decode("utf-8"), object_pairs_hook=no_dups)
    if not isinstance(doc, dict):
        raise ValueError(f"Expected JSON object in {path}")
    return doc


def assert_canonical_json_file(path: Path) -> dict:
    doc = load_strict_json(path)
    expected = tooling.canonical_json_bytes(doc)
    actual = path.read_bytes()
    if actual != expected:
        raise ValueError(f"Non-canonical 09D JSON encoding in {path} (expected sorted keys, 2-space indent, ASCII escapes, LF)")
    return doc


def _validate_scalar_or_array(value, field: dict) -> None:
    kind = field["kind"]
    if value is None:
        raise ValueError(f"Field {field['key']}: null value forbidden")
    if kind == "boolean":
        if type(value) is not bool:
            raise ValueError(f"Field {field['key']}: expected boolean")
    elif kind == "integer":
        if type(value) is not int:
            raise ValueError(f"Field {field['key']}: expected integer")
        if "min" in field and value < field["min"]:
            raise ValueError(f"Field {field['key']}: below min")
        if "max" in field and value > field["max"]:
            raise ValueError(f"Field {field['key']}: above max")
    elif kind == "number":
        if type(value) not in (int, float) or type(value) is bool:
            raise ValueError(f"Field {field['key']}: expected number")
        if "min" in field and value < field["min"]:
            raise ValueError(f"Field {field['key']}: below min")
        if "max" in field and value > field["max"]:
            raise ValueError(f"Field {field['key']}: above max")
    elif kind == "string":
        if type(value) is not str:
            raise ValueError(f"Field {field['key']}: expected string")
        if any(ord(ch) < 32 or ord(ch) == 127 for ch in value):
            raise ValueError(f"Field {field['key']}: control characters forbidden")
        min_l = field.get("minLength", 0)
        max_l = field.get("maxLength", 1024)
        if not (min_l <= len(value) <= max_l):
            raise ValueError(f"Field {field['key']}: string length out of range")
        if "enum" in field and value not in field["enum"]:
            raise ValueError(f"Field {field['key']}: value not in enum")
    elif kind == "array":
        if not isinstance(value, list):
            raise ValueError(f"Field {field['key']}: expected array")
        min_l = field.get("minLength", 0)
        max_l = field.get("maxLength", 128)
        if not (min_l <= len(value) <= max_l):
            raise ValueError(f"Field {field['key']}: array length out of range")
        item_kind = field.get("items")
        seen = []
        for elem in value:
            _validate_scalar_or_array(elem, {"key": field["key"], "kind": item_kind})
            if elem in seen:
                raise ValueError(f"Field {field['key']}: duplicate array element")
            seen.append(elem)
    else:
        raise ValueError(f"Field {field['key']}: unsupported value kind {kind!r}")


def lower_settings(settings_doc: dict, layers: list = None, *, secrets: tuple = (), complete: bool = True) -> tuple:
    """Validate an 09D settings.json document and lower layers into rules.json, defaults.json, and server.json."""
    layers = layers or []
    required_top = {"schema", "id", "version", "groups", "fields"}
    if set(settings_doc.keys()) != required_top or settings_doc["schema"] != 1:
        raise ValueError("settings.json must contain exact top-level keys schema=1, id, version, groups, fields")
    if not isinstance(settings_doc["id"], str) or not ID_RE.fullmatch(settings_doc["id"]):
        raise ValueError("Invalid settings id")
    if type(settings_doc["version"]) is not int or settings_doc["version"] < 1:
        raise ValueError("Invalid settings version")
    groups = settings_doc["groups"]
    if not isinstance(groups, dict) or not groups:
        raise ValueError("settings groups must be a non-empty object")
    for gkey, gval in groups.items():
        if not KEY_RE.fullmatch(gkey) or not isinstance(gval, dict) or set(gval.keys()) != {"label", "order"}:
            raise ValueError(f"Invalid settings group: {gkey}")
    raw_fields = settings_doc["fields"]
    if not isinstance(raw_fields, list) or not (1 <= len(raw_fields) <= 256):
        raise ValueError("settings fields must contain 1..256 items")

    fields = {}
    rules = {}
    values = {}
    secret_keys = set()
    for f in raw_fields:
        if not isinstance(f, dict):
            raise ValueError("Field entry must be an object")
        req_f = {"key", "label", "description", "group", "order", "kind", "visibility", "required", "apply"}
        allowed_f = req_f | {"default", "min", "max", "minLength", "maxLength", "enum", "items", "visibleIf"}
        if not req_f <= set(f.keys()) or not set(f.keys()) <= allowed_f:
            raise ValueError(f"Invalid field keys for {f.get('key')!r}")
        key = f["key"]
        if not isinstance(key, str) or not KEY_RE.fullmatch(key) or key in fields:
            raise ValueError(f"Duplicate or invalid field key: {key!r}")
        if f["group"] not in groups:
            raise ValueError(f"Unknown group {f['group']!r} on field {key}")
        if f["visibility"] not in ("public", "server") or f["apply"] not in ("reload", "restart"):
            raise ValueError(f"Invalid visibility or apply on field {key}")
        if type(f["required"]) is not bool:
            raise ValueError(f"Invalid required flag on field {key}")
        fields[key] = f

    for key, f in fields.items():
        if any(k.startswith(key + ".") for k in fields):
            raise ValueError(f"Field key {key} shadows nested group")
        kind = f["kind"]
        if kind == "secret":
            forbidden = {"default", "visibleIf", "enum", "items", "min", "max", "minLength", "maxLength"}
            if f["visibility"] != "server" or f["apply"] != "restart" or (forbidden & set(f.keys())):
                raise ValueError(f"Invalid secret field definition: {key}")
            secret_keys.add(key)
            continue
        if ("items" in f) != (kind == "array"):
            raise ValueError(f"Invalid items constraint on {key}")
        if "enum" in f and kind != "string":
            raise ValueError(f"enum allowed only on string field {key}")
        if ({"min", "max"} & set(f.keys())) and kind not in ("integer", "number"):
            raise ValueError(f"min/max allowed only on numeric field {key}")
        if ({"minLength", "maxLength"} & set(f.keys())) and kind not in ("string", "array"):
            raise ValueError(f"minLength/maxLength allowed only on string/array field {key}")
        if f.get("minLength", 0) > f.get("maxLength", 1024):
            raise ValueError(f"minLength > maxLength on {key}")
        if "visibleIf" in f:
            vif = f["visibleIf"]
            ref = vif.get("key")
            if ref not in rules or rules[ref]["visibility"] != "public" or rules[ref]["kind"] == "array":
                raise ValueError(f"Invalid visibleIf reference on {key}")
            _validate_scalar_or_array(vif.get("equals"), fields[ref])
        rules[key] = {k: f[k] for k in ("kind", "visibility", "required", "items", "enum", "min", "max") if k in f}

    if not set(secrets) <= secret_keys:
        raise ValueError("Unknown secret key supplied")

    def apply_val(k: str, val) -> None:
        if k not in rules:
            raise ValueError(f"Undeclared configuration key: {k}")
        _validate_scalar_or_array(val, fields[k])
        values[k] = val

    for key, f in fields.items():
        if "default" in f:
            apply_val(key, f["default"])
    for layer in layers:
        if not isinstance(layer, dict):
            raise ValueError("Settings override layer must be an object")
        for key, val in layer.items():
            apply_val(key, val)

    if complete:
        for key, f in fields.items():
            if f["required"]:
                if f["kind"] == "secret" and key not in secrets:
                    raise ValueError(f"Missing required secret: {key}")
                if f["kind"] != "secret" and key not in values:
                    raise ValueError(f"Missing required setting: {key}")

    schema_doc = {"version": settings_doc["version"], "rules": rules}
    lowered = {}
    for key, val in sorted(values.items()):
        bucket = "server" if rules[key]["visibility"] == "server" else "defaults"
        node = lowered.setdefault(bucket, {"version": settings_doc["version"], "values": {}})["values"]
        *parts, leaf = key.split(".")
        for part in parts:
            node = node.setdefault(part, {})
        node[leaf] = val
    return schema_doc, lowered


def resolve_recipe_lock_bytes(recipe_doc: dict, selected: tuple = (), definitions: dict = None) -> bytes:
    """Validate an 09D recipe.json and produce exact schema 1 forma.lock bytes matching SDK deployment.py."""
    required_keys = {
        "schema", "framework", "fingerprint", "id", "version", "name", "description",
        "publisher", "source", "experience", "map", "required", "optional", "packages",
        "defaults", "server", "requirements",
    }
    optional_keys = {"origin", "upgrade", "importSha256"}
    if not required_keys <= set(recipe_doc.keys()) or not set(recipe_doc.keys()) <= (required_keys | optional_keys):
        raise ValueError(f"Invalid recipe.json top-level keys for {recipe_doc.get('id')!r}")
    if recipe_doc["schema"] != 1 or recipe_doc["framework"] != tooling.FRAMEWORK_VERSION:
        raise ValueError("Unsupported recipe schema or framework version")
    if recipe_doc["fingerprint"] != tooling.SDK_FINGERPRINT:
        raise ValueError(
            f"Recipe {recipe_doc['id']} fingerprint mismatch: {recipe_doc['fingerprint']} != {tooling.SDK_FINGERPRINT}"
        )
    for field in ("id", "publisher", "experience"):
        if not ID_RE.fullmatch(recipe_doc[field]):
            raise ValueError(f"Invalid recipe {field}: {recipe_doc[field]!r}")
    if not SEMVER_RE.fullmatch(recipe_doc["version"]):
        raise ValueError(f"Invalid recipe version: {recipe_doc['version']!r}")
    if not MAP_RE.fullmatch(recipe_doc["map"]):
        raise ValueError(f"Invalid recipe map: {recipe_doc['map']!r}")
    remote = recipe_doc["source"] in ("community", "official")
    if remote != ("origin" in recipe_doc):
        raise ValueError("origin must be present if and only if source is community or official")
    if ("importSha256" in recipe_doc) != (recipe_doc["source"] == "import"):
        raise ValueError("importSha256 must be present if and only if source is import")

    pins = {}
    for p in recipe_doc["packages"]:
        pid = p["id"]
        if pid in pins or not ID_RE.fullmatch(pid) or not SEMVER_RE.fullmatch(p["version"]) or not HEX64_RE.fullmatch(p["checksum"]):
            raise ValueError(f"Invalid or duplicate package pin in recipe {recipe_doc['id']}: {pid!r}")
        if p["kind"] not in ("resource", "bundle"):
            raise ValueError(f"Invalid package kind: {p['kind']!r}")
        pins[pid] = p

    req_roots = set(recipe_doc["required"])
    opt_roots = set(recipe_doc["optional"])
    if req_roots & opt_roots:
        raise ValueError("required and optional roots must be disjoint")
    if not set(selected) <= opt_roots:
        raise ValueError("selected contains unknown optional package")

    # Topological reachability & cycle check
    def closure(start_roots):
        visited = set()
        visiting = set()
        ordered = []

        def dfs(node):
            if node in visited:
                return
            if node in visiting:
                raise ValueError(f"Cycle detected at {node}")
            if node not in pins:
                raise ValueError(f"Missing package pin: {node}")
            visiting.add(node)
            for dep, dep_ver in sorted(pins[node]["dependencies"].items()):
                if dep not in pins or pins[dep]["version"] != dep_ver:
                    raise ValueError(f"Dependency pin mismatch: {node} -> {dep}@{dep_ver}")
                dfs(dep)
            visiting.remove(node)
            visited.add(node)
            ordered.append(node)

        for r in sorted(start_roots):
            dfs(r)
        return ordered

    all_reachable = set(closure(req_roots | opt_roots))
    if all_reachable != set(pins.keys()):
        raise ValueError("Unreachable package pin in recipe")
    if opt_roots & set(closure(req_roots)):
        raise ValueError("Optional package reachable from required roots")

    if not set(recipe_doc["defaults"].keys()) <= set(pins.keys()):
        raise ValueError("defaults references unknown package")

    cap_union = set()
    for pid, pin in pins.items():
        for cap in pin["capabilities"]:
            if not CAP_RE.fullmatch(cap):
                raise ValueError(f"Invalid capability {cap!r}")
            cap_union.add(cap)
        if pid in recipe_doc["defaults"] and "settingsSha256" not in pin:
            raise ValueError(f"Recipe defaults for {pid} require settingsSha256")
        if "settingsSha256" in pin and definitions is not None:
            if pid not in definitions:
                raise ValueError(f"Missing settings definition for {pid}")
            sdoc = definitions[pid]
            if sdoc.get("id") != pid or tooling.canonical_digest(sdoc) != pin["settingsSha256"]:
                raise ValueError(f"settingsSha256 mismatch for {pid}")
            lower_settings(sdoc, [recipe_doc["defaults"].get(pid, {})], complete=False)

    if cap_union != set(recipe_doc["requirements"]["capabilities"]):
        raise ValueError(
            f"requirements.capabilities mismatch in {recipe_doc['id']}: "
            f"{sorted(recipe_doc['requirements']['capabilities'])} != {sorted(cap_union)}"
        )

    final_roots = req_roots | set(selected)
    seq = closure(final_roots)
    if not seq:
        return b""

    lines = ["schema = 1", "", "[roots]"]
    for name in sorted(final_roots):
        lines.append(f'"{name}" = "={pins[name]["version"]}"')
    for pid in sorted(seq):
        pin = pins[pid]
        lines.extend(["", "[[package]]"])
        fields = {
            "id": pid,
            "version": pin["version"],
            "source": "path",
            "origin": f"packages/{pid}",
            "checksum": pin["checksum"],
            "dependencies": sorted(pin["dependencies"].keys()),
            "kind": pin["kind"],
        }
        for key in ("id", "version", "source", "origin", "checksum", "dependencies", "kind"):
            lines.append(f"{key} = {json.dumps(fields[key])}")
    return ("\n".join(lines) + "\n").encode("utf-8")


def build_recipe_index(repo_root: Path) -> dict:
    """Build deterministic Manager-consumable official recipe index from recipes/*/recipe.json + settings."""
    entries = []
    for meta in RECIPE_CATALOG:
        rid = meta["id"]
        rpath = repo_root / "recipes" / meta["dir"] / "recipe.json"
        rdoc = assert_canonical_json_file(rpath)
        definitions = {}
        config_fields = []
        settings_refs = {}
        for pid, rel_settings in sorted(meta["settings"].items()):
            spath = repo_root / rel_settings
            sdoc = assert_canonical_json_file(spath)
            definitions[pid] = sdoc
            settings_refs[pid] = {
                "path": rel_settings,
                "sha256": tooling.canonical_digest(sdoc),
                "version": sdoc["version"],
            }
            for f in sorted(sdoc["fields"], key=lambda x: (sdoc["groups"][x["group"]]["order"], x["group"], x["order"], x["key"])):
                field_summary = {
                    "package": pid,
                    "key": f["key"],
                    "label": f["label"],
                    "description": f["description"],
                    "group": f["group"],
                    "groupLabel": sdoc["groups"][f["group"]]["label"],
                    "kind": f["kind"],
                    "visibility": f["visibility"],
                    "required": f["required"],
                    "apply": f["apply"],
                }
                for opt in ("default", "min", "max", "minLength", "maxLength", "enum", "items"):
                    if opt in f:
                        field_summary[opt] = f[opt]
                config_fields.append(field_summary)

        lock_bytes = resolve_recipe_lock_bytes(rdoc, definitions=definitions)
        lock_path = repo_root / "recipes" / meta["dir"] / "forma.lock"
        if lock_bytes:
            if not lock_path.is_file() or lock_path.read_bytes() != lock_bytes:
                raise RuntimeError(f"Lock file out of sync with recipe: {lock_path}")
            lock_rel = f"recipes/{meta['dir']}/forma.lock"
            lock_sha = sha256_bytes(lock_bytes)
        else:
            lock_rel = None
            lock_sha = EMPTY_SHA256

        entries.append({
            "id": rdoc["id"],
            "name": rdoc["name"],
            "description": rdoc["description"],
            "version": rdoc["version"],
            "publisher": rdoc["publisher"],
            "source": rdoc["source"],
            "recipePath": f"recipes/{meta['dir']}/recipe.json",
            "recipeSha256": sha256_file(rpath),
            "lockPath": lock_rel,
            "lockSha256": lock_sha,
            "compatibility": {
                "framework": rdoc["framework"],
                "runtime": "^1.0.0",
                "fingerprint": rdoc["fingerprint"],
                "map": rdoc["map"],
            },
            "dependencies": [
                {
                    "id": p["id"],
                    "version": p["version"],
                    "kind": p["kind"],
                    "checksum": p["checksum"],
                    "dependencies": p["dependencies"],
                }
                for p in rdoc["packages"]
            ],
            "installationRequirements": {
                "freeBytes": rdoc["requirements"]["freeBytes"],
                "capabilities": rdoc["requirements"]["capabilities"],
                "packageCount": len(rdoc["packages"]),
            },
            "serverDefaults": rdoc["server"],
            "settings": settings_refs,
            "configurationFields": config_fields,
            "supportedExecutionModes": meta["supportedExecutionModes"],
        })

    return {
        "schema": 1,
        "framework": tooling.FRAMEWORK_VERSION,
        "fingerprint": tooling.SDK_FINGERPRINT,
        "sdkCommit": tooling.SDK_COMMIT,
        "recipes": entries,
    }


def _parse_override_arg(raw: str) -> tuple:
    if "=" not in raw:
        raise ValueError(f"Override must use key=value syntax: {raw!r}")
    key, val_str = raw.split("=", 1)
    key = key.strip()
    if val_str == "true":
        return key, True
    if val_str == "false":
        return key, False
    if re.fullmatch(r"-?[0-9]+", val_str):
        return key, int(val_str)
    try:
        parsed = json.loads(val_str)
        if isinstance(parsed, (list, float, int, bool, str)):
            return key, parsed
    except json.JSONDecodeError:
        pass
    return key, val_str


def _render_server_toml(
    *,
    profile_slug: str,
    name: str,
    description: str,
    map_path: str,
    has_experience: bool,
    start_resources: list,
    lock_sha256: str,
    max_players: int,
    tick_hz: int,
    visibility: str,
    op_net: str,
    op_sec: str,
    op_acc: str,
    op_files: dict,
) -> str:
    lines = [
        "schema = 1",
        f'profile = "{profile_slug}"',
        f"name = {json.dumps(name)}",
        f"description = {json.dumps(description)}",
        f'map = "{map_path}"',
        f'experience = "{"experience" if has_experience else "none"}"',
        'bind = "127.0.0.1"',
        "port = 7777",
        f"maxPlayers = {max_players}",
        f"tickHz = {tick_hz}",
        f'visibility = "{visibility}"',
        "",
        "[admission]",
        'mode = "anyone"',
        "whitelist = []",
        "queue = 0",
        "reserved = 0",
        "priority = []",
        "maintenance = false",
        "",
        "[resources]",
        f"start = {json.dumps(start_resources)}",
        f'lockSha256 = "{lock_sha256 if has_experience else "none"}"',
        "",
        "[operator]",
        f'network = "{op_net}"',
        f'security = "{op_sec}"',
        f'access = "{op_acc}"',
    ]
    if op_files:
        lines.append("")
        lines.append("[operator.files]")
        for rel, digest in sorted(op_files.items()):
            lines.append(f'"{rel}" = "{digest}"')
    lines.extend([
        "",
        "[logging]",
        'level = "info"',
        "retentionDays = 7",
        "",
        "[shutdown]",
        "graceSeconds = 30",
        "restartUTC = []",
        "",
        "[storage]",
        'mode = "memory"',
        "quotaMiB = 256",
        "",
    ])
    return "\n".join(lines)


def deploy_recipe(
    *,
    repo_root: Path,
    recipe_id: str,
    output_dir: Path,
    cli_path: str,
    overrides: dict = None,
    data_dir: Path = None,
) -> dict:
    """Provision a clean, sealed, CLI-validated server profile directly from a declarative 09D recipe."""
    overrides = overrides or {}
    meta = next((m for m in RECIPE_CATALOG if m["id"] == recipe_id), None)
    if meta is None:
        raise SystemExit(f"Unknown recipe ID: {recipe_id!r} (expected one of {[m['id'] for m in RECIPE_CATALOG]})")

    profile_dir = output_dir.resolve()
    profile_slug = profile_dir.name
    if not PROFILE_SLUG_RE.fullmatch(profile_slug):
        raise SystemExit(
            f"Output leaf directory {profile_slug!r} must be a valid server profile slug matching ^[a-z][a-z0-9_-]*$"
        )

    rdoc = assert_canonical_json_file(repo_root / "recipes" / meta["dir"] / "recipe.json")
    definitions = {
        pid: assert_canonical_json_file(repo_root / rel)
        for pid, rel in meta["settings"].items()
    }
    expected_lock = resolve_recipe_lock_bytes(rdoc, definitions=definitions)

    # Validate overrides before mutating anything on disk (fail closed!).
    lowered_configs = {}
    if overrides and not definitions:
        raise ValueError(f"Recipe {recipe_id} declares no configurable package settings; unexpected overrides: {sorted(overrides)}")
    for pid, sdoc in definitions.items():
        recipe_layer = rdoc["defaults"].get(pid, {})
        schema_doc, lowered = lower_settings(sdoc, [recipe_layer, overrides], complete=True)
        lowered_configs[pid] = (schema_doc, lowered)

    # Stage in a fresh private sibling directory first, then install cleanly so repeated deployment is safe.
    profile_dir.parent.mkdir(parents=True, exist_ok=True)
    if profile_dir.exists():
        # Preserve only safe replacement when re-deploying into an existing provisioned profile.
        if not (profile_dir / "server.toml").is_file():
            raise RuntimeError(f"Refusing to overwrite non-profile existing directory: {profile_dir}")
        shutil.rmtree(profile_dir)
    profile_dir.mkdir(parents=True)

    env = dict(os.environ)
    if data_dir is not None:
        data_dir.mkdir(parents=True, exist_ok=True)
        env["FORMA_DATA_DIR"] = str(data_dir)

    has_experience = bool(rdoc["packages"])
    op_files = {}
    if has_experience:
        exp_dir = profile_dir / "experience"
        pkgs_dir = exp_dir / "packages"
        pkgs_dir.mkdir(parents=True)
        exp_deps = []
        exp_srcs = []
        for p in rdoc["packages"]:
            pid = p["id"]
            src_pkg = repo_root / meta["packageSources"][pid]
            dst_pkg = pkgs_dir / pid
            shutil.copytree(src_pkg, dst_pkg, ignore=shutil.ignore_patterns("dist", ".forma", ".DS_Store"))
            exp_deps.append(f'"{pid}" = "={p["version"]}"')
            exp_srcs.append(f'"{pid}" = "packages/{pid}"')

        exp_toml = "\n".join([
            "schema = 1",
            "",
            "[dependencies]",
            *exp_deps,
            "",
            "[sources]",
            *exp_srcs,
            "",
        ])
        vf.write_lf(exp_dir / "experience.toml", exp_toml)
        (exp_dir / "forma.lock").write_bytes(expected_lock)

        proc = subprocess.run(
            [cli_path, "--offline", "install", "--frozen"],
            cwd=str(exp_dir),
            env=env,
            capture_output=True,
            text=True,
        )
        if proc.returncode != 0:
            raise RuntimeError(
                f"Frozen install failed for recipe {recipe_id}:\nSTDOUT:\n{proc.stdout}\nSTDERR:\n{proc.stderr}"
            )
        if (exp_dir / "forma.lock").read_bytes() != expected_lock:
            raise RuntimeError(f"Frozen install mutated forma.lock for recipe {recipe_id}")
        shutil.rmtree(exp_dir / ".forma", ignore_errors=True)

        op_dir = profile_dir / "operator"
        op_dir.mkdir(parents=True)
        src_op = repo_root / meta["operatorDir"]
        for base_name in ("network.json", "security.json", "access.json"):
            shutil.copyfile(src_op / base_name, op_dir / base_name)
        op_net = sha256_file(op_dir / "network.json")
        op_sec = sha256_file(op_dir / "security.json")
        op_acc = sha256_file(op_dir / "access.json")

        for pid, (schema_doc, lowered) in sorted(lowered_configs.items()):
            cfg_dir = op_dir / "config" / pid
            cfg_dir.mkdir(parents=True)
            rules_path = cfg_dir / "rules.json"
            rules_path.write_bytes(tooling.canonical_json_bytes(schema_doc))
            op_files[f"config/{pid}/rules.json"] = sha256_file(rules_path)
            for bucket in ("defaults", "server"):
                if bucket in lowered:
                    bpath = cfg_dir / f"{bucket}.json"
                    bpath.write_bytes(tooling.canonical_json_bytes(lowered[bucket]))
                    op_files[f"config/{pid}/{bucket}.json"] = sha256_file(bpath)
    else:
        op_net = EMPTY_SHA256
        op_sec = EMPTY_SHA256
        op_acc = EMPTY_SHA256

    server_toml = _render_server_toml(
        profile_slug=profile_slug,
        name=rdoc["name"],
        description=rdoc["description"],
        map_path=rdoc["map"],
        has_experience=has_experience,
        start_resources=list(rdoc["required"]),
        lock_sha256=sha256_bytes(expected_lock) if has_experience else "none",
        max_players=rdoc["server"]["maxPlayers"],
        tick_hz=rdoc["server"]["tickHz"],
        visibility=rdoc["server"]["visibility"],
        op_net=op_net,
        op_sec=op_sec,
        op_acc=op_acc,
        op_files=op_files,
    )
    vf.write_lf(profile_dir / "server.toml", server_toml)
    vf.enforce_private_permissions(profile_dir)
    vf.verify_windows_profile_permissions(profile_dir, has_experience=has_experience)

    val_proc = subprocess.run(
        [cli_path, "--offline", "server", "validate", "--json"],
        cwd=str(profile_dir),
        env=env,
        capture_output=True,
        text=True,
    )
    if val_proc.returncode != 0:
        raise RuntimeError(
            f"CLI server validate failed for provisioned recipe {recipe_id}:\n"
            f"STDOUT:\n{val_proc.stdout}\nSTDERR:\n{val_proc.stderr}"
        )
    val_json = json.loads(val_proc.stdout)
    if not val_json.get("ok") or not val_json.get("valid"):
        raise RuntimeError(f"Unexpected server validate payload for {recipe_id}: {val_json}")
    if val_json.get("fingerprint") != tooling.SDK_FINGERPRINT:
        raise RuntimeError(
            f"CLI reported incompatible fingerprint {val_json.get('fingerprint')} != {tooling.SDK_FINGERPRINT}. "
            "Do not silently continue with an incompatible CLI; pin 09E."
        )
    if val_json.get("order") != list(rdoc["required"]):
        raise RuntimeError(f"Unexpected startup order for {recipe_id}: {val_json.get('order')}")

    return {
        "recipe": recipe_id,
        "profile": str(profile_dir),
        "profileSlug": profile_slug,
        "fingerprint": val_json["fingerprint"],
        "order": val_json["order"],
        "serverTomlSha256": sha256_file(profile_dir / "server.toml"),
        "lockSha256": sha256_bytes(expected_lock) if has_experience else "none",
    }


def cmd_build_index(args: argparse.Namespace) -> None:
    root = find_repo_root()
    index = build_recipe_index(root)
    out_path = root / "recipes" / "index.json"
    out_path.write_bytes(tooling.canonical_json_bytes(index))
    print(json.dumps({"index": str(out_path), "sha256": sha256_file(out_path), "count": len(index["recipes"])}, indent=2))


def cmd_deploy(args: argparse.Namespace) -> None:
    root = find_repo_root()
    cli = tooling.resolve_trusted_cli(args.cli, root_dir=root)
    overrides = {}
    for item in args.override or []:
        k, v = _parse_override_arg(item)
        overrides[k] = v
    res = deploy_recipe(
        repo_root=root,
        recipe_id=args.recipe,
        output_dir=Path(args.output),
        cli_path=cli,
        overrides=overrides,
    )
    print(json.dumps(res, indent=2))


def _verify_negative_settings(settings_doc: dict) -> dict:
    """Confirm invalid settings layers fail closed for the intended validation reasons."""
    bad_cases = {
        "unknownKey": {"voting.nonexistent": "x"},
        "nullValue": {"voting.question": None},
        "wrongTypeInt": {"voting.min_votes_to_close": "two"},
        "belowMinInt": {"voting.min_votes_to_close": -1},
        "aboveMaxInt": {"voting.min_votes_to_close": 999},
        "emptyRequiredString": {"voting.question": ""},
        "controlCharString": {"voting.option1": "bad\nline"},
        "boolCoercion": {"voting.allow_tie_close": "true"},
    }
    results = {}
    for label, layer in bad_cases.items():
        rejected = False
        try:
            lower_settings(settings_doc, [layer], complete=True)
        except ValueError:
            rejected = True
        if not rejected:
            raise RuntimeError(f"Invalid settings case {label!r} was unexpectedly accepted")
        results[label] = True
    return results


def cmd_verify_all(args: argparse.Namespace) -> None:
    root = find_repo_root()
    cli = tooling.resolve_trusted_cli(args.cli, root_dir=root)
    sdk_dir = Path(args.sdk).resolve() if args.sdk else None

    # 1. Canonical JSON, schema/semantic validation, and index match
    expected_index = build_recipe_index(root)
    index_path = root / "recipes" / "index.json"
    actual_index = assert_canonical_json_file(index_path)
    if actual_index != expected_index:
        raise RuntimeError("recipes/index.json is out of sync with recipes/*/recipe.json; run scripts/recipes.py build-index")

    voting_settings = assert_canonical_json_file(root / "recipes" / "forma.voting" / "settings" / "demo.voting.settings.json")
    neg_settings = _verify_negative_settings(voting_settings)

    with tempfile.TemporaryDirectory(prefix="forma-recipes-verify-") as tmp:
        tmp_root = Path(tmp).resolve()
        data_dir = tmp_root / "data"

        sdk_verified = False
        if sdk_dir is not None:
            tooling.verify_cli_accepts_sdk(cli, sdk_dir, data_dir)
            sdk_verified = True
            # Cross-validate every recipe + lock directly against 09D SDK deployment.py when Python 3.11+ is available.
            if sys.version_info >= (3, 11):
                for meta in RECIPE_CATALOG:
                    rpath = root / "recipes" / meta["dir"] / "recipe.json"
                    cmd = [sys.executable, str(sdk_dir / "scripts" / "deployment.py"), str(rpath)]
                    for sp in meta["settings"].values():
                        cmd.extend(["--settings", str(root / sp)])
                    sdk_lock = subprocess.check_output(cmd)
                    lock_file = root / "recipes" / meta["dir"] / "forma.lock"
                    expected_b = lock_file.read_bytes() if lock_file.is_file() else b""
                    if sdk_lock != expected_b:
                        raise RuntimeError(f"SDK deployment.py lock mismatch for {meta['id']}")

        # 2. Deterministic build & checksum verification of every recipe package (including forma.empty & demo.voting)
        package_checks = {}
        for meta in RECIPE_CATALOG:
            rdoc = assert_canonical_json_file(root / "recipes" / meta["dir"] / "recipe.json")
            for pin in rdoc["packages"]:
                pid = pin["id"]
                src_pkg = root / meta["packageSources"][pid]
                stage = tmp_root / f"pkg-{pid}"
                shutil.copytree(src_pkg, stage, ignore=shutil.ignore_patterns("dist", ".forma", ".DS_Store"))
                subprocess.run([cli, "--offline", "validate"], cwd=str(stage), check=True, capture_output=True)
                env = dict(os.environ, FORMA_DATA_DIR=str(data_dir))
                if sdk_verified:
                    subprocess.run([cli, "--offline", "sdk", "link"], cwd=str(stage), env=env, check=True, capture_output=True)
                chk = json.loads(
                    subprocess.check_output([cli, "--offline", "check", "--json"], cwd=str(stage), env=env, text=True)
                )
                if not chk.get("ok"):
                    raise RuntimeError(f"Package check failed for {pid}: {chk}")
                subprocess.run([cli, "--offline", "build", "--split"], cwd=str(stage), env=env, check=True, capture_output=True)
                first = {p.name: p.read_bytes() for p in sorted((stage / "dist").glob("*.forma"))}
                full_name = f"{pid}-{pin['version']}.forma"
                actual_sum = sha256_bytes(first[full_name])
                if actual_sum != pin["checksum"]:
                    raise RuntimeError(f"Recipe {meta['id']} pin checksum mismatch for {pid}: {actual_sum} != {pin['checksum']}")
                shutil.rmtree(stage / "dist")
                subprocess.run([cli, "--offline", "build", "--split"], cwd=str(stage), env=env, check=True, capture_output=True)
                second = {p.name: p.read_bytes() for p in sorted((stage / "dist").glob("*.forma"))}
                if first != second:
                    raise RuntimeError(f"Non-deterministic split build for {pid}")
                package_checks[pid] = {
                    "fullSha256": actual_sum,
                    "archives": sorted(first.keys()),
                }

        # 3. Clean deployment, repeated deployment, Unicode+spaced deployment, and custom voting settings deployment
        deployments = {}
        for meta in RECIPE_CATALOG:
            rid = meta["id"]
            slug = rid.replace(".", "-")
            target = tmp_root / "clean" / slug
            first_dep = deploy_recipe(repo_root=root, recipe_id=rid, output_dir=target, cli_path=cli, data_dir=data_dir)
            second_dep = deploy_recipe(repo_root=root, recipe_id=rid, output_dir=target, cli_path=cli, data_dir=data_dir)
            if first_dep["serverTomlSha256"] != second_dep["serverTomlSha256"]:
                raise RuntimeError(f"Repeated deployment of {rid} produced different server.toml digest")
            # Unicode + spaced directory deployment
            uni_target = tmp_root / "Deploy Caf\u00e9 Space" / slug
            uni_dep = deploy_recipe(repo_root=root, recipe_id=rid, output_dir=uni_target, cli_path=cli, data_dir=data_dir)
            deployments[rid] = {
                "clean": first_dep,
                "repeatedDeterministic": True,
                "unicodeSpacedValidated": uni_dep["fingerprint"] == tooling.SDK_FINGERPRINT,
            }

        # Custom settings override deployment for forma.voting (zero Lua edits)
        custom_target = tmp_root / "custom-settings" / "voting-custom"
        custom_dep = deploy_recipe(
            repo_root=root,
            recipe_id="forma.voting",
            output_dir=custom_target,
            cli_path=cli,
            overrides={
                "voting.question": "Choose the next track",
                "voting.option1": "Canyon Sprint",
                "voting.min_votes_to_close": 2,
                "voting.allow_tie_close": False,
                "voting.announce_peer_events": False,
            },
            data_dir=data_dir,
        )
        custom_defaults = json.loads((custom_target / "operator" / "config" / "demo.voting" / "defaults.json").read_text(encoding="utf-8"))
        assert custom_defaults["values"]["voting"]["question"] == "Choose the next track"
        assert custom_defaults["values"]["voting"]["min_votes_to_close"] == 2
        assert custom_defaults["values"]["voting"]["allow_tie_close"] is False
        custom_server = json.loads((custom_target / "operator" / "config" / "demo.voting" / "server.json").read_text(encoding="utf-8"))
        assert custom_server["values"]["voting"]["announce_peer_events"] is False
        assert "audit_tag" not in custom_defaults["values"]["voting"]

    print(json.dumps({
        "ok": True,
        "framework": tooling.FRAMEWORK_VERSION,
        "sdkCommit": tooling.SDK_COMMIT,
        "sdkFingerprint": tooling.SDK_FINGERPRINT,
        "sdkVerified": sdk_verified,
        "indexSha256": sha256_file(index_path),
        "recipes": [m["id"] for m in RECIPE_CATALOG],
        "packages": package_checks,
        "negativeSettingsRejected": neg_settings,
        "deployments": deployments,
        "customVotingSettingsValidated": custom_dep["serverTomlSha256"],
    }, indent=2))


def cmd_package(args: argparse.Namespace) -> None:
    """Assemble an offline, deterministic recipe distribution bundle (forma-recipes-1.0.0)."""
    root = find_repo_root()
    cli = tooling.resolve_trusted_cli(args.cli, root_dir=root)
    out_dir = Path(args.output).resolve()
    if out_dir.exists():
        if not args.overwrite:
            raise SystemExit(f"Output directory already exists: {out_dir} (pass --overwrite)")
        shutil.rmtree(out_dir)
    out_dir.mkdir(parents=True)

    # Copy canonical recipes, packages, settings, operator templates, and verifier scripts
    shutil.copytree(root / "recipes", out_dir / "recipes", ignore=shutil.ignore_patterns(".DS_Store"))
    shutil.copytree(root / "packages" / "forma.empty", out_dir / "packages" / "forma.empty", ignore=shutil.ignore_patterns("dist", ".forma", ".DS_Store"))
    shutil.copytree(
        root / "fixtures" / "voting" / "experience" / "packages" / "voting",
        out_dir / "fixtures" / "voting" / "experience" / "packages" / "voting",
        ignore=shutil.ignore_patterns("dist", ".forma", ".DS_Store"),
    )
    shutil.copytree(
        root / "fixtures" / "voting" / "operator",
        out_dir / "fixtures" / "voting" / "operator",
        ignore=shutil.ignore_patterns(".DS_Store"),
    )
    scripts_out = out_dir / "scripts"
    scripts_out.mkdir(parents=True)
    for name in ("recipes.py", "tooling.py", "voting_fixture.py"):
        shutil.copyfile(root / "scripts" / name, scripts_out / name)

    # Build deterministic split .forma archives for all recipe packages
    archives_dir = out_dir / "archives"
    archives_dir.mkdir()
    archive_hashes = {}
    with tempfile.TemporaryDirectory(prefix="forma-recipes-pkg-") as tmp:
        t = Path(tmp).resolve()
        env = dict(os.environ, FORMA_DATA_DIR=str(t / "data"))
        for meta in RECIPE_CATALOG:
            for pid, rel_src in sorted(meta["packageSources"].items()):
                stage = t / pid
                shutil.copytree(root / rel_src, stage, ignore=shutil.ignore_patterns("dist", ".forma", ".DS_Store"))
                subprocess.run([cli, "--offline", "build", "--split"], cwd=str(stage), env=env, check=True, capture_output=True)
                for art in sorted((stage / "dist").glob("*.forma")):
                    dst = archives_dir / art.name
                    shutil.copyfile(art, dst)
                    archive_hashes[f"archives/{art.name}"] = sha256_file(dst)

    provenance = {
        "schema": 1,
        "artifact": ARTIFACT_NAME,
        "framework": tooling.FRAMEWORK_VERSION,
        "sdkCommit": tooling.SDK_COMMIT,
        "sdkFingerprint": tooling.SDK_FINGERPRINT,
        "cliBaselineCommit": tooling.CLI_COMMIT,
        "formaBaselineCommit": tooling.FORMA_COMMIT,
        "recipes": [m["id"] for m in RECIPE_CATALOG],
        "archives": archive_hashes,
    }
    (out_dir / "provenance.json").write_bytes(tooling.canonical_json_bytes(provenance))

    files = sorted(
        (p for p in out_dir.rglob("*") if p.is_file() and p.name != "checksums.sha256"),
        key=lambda p: p.relative_to(out_dir).as_posix(),
    )
    vf.write_lf(
        out_dir / "checksums.sha256",
        "\n".join(f"{sha256_file(p)}  {p.relative_to(out_dir).as_posix()}" for p in files) + "\n",
    )

    summary = {
        "output": str(out_dir),
        "fileCount": len(files),
        "checksumsSha256": sha256_file(out_dir / "checksums.sha256"),
        "archives": archive_hashes,
    }
    if args.zip:
        zip_path = Path(args.zip).resolve()
        zip_path.parent.mkdir(parents=True, exist_ok=True)
        all_files = sorted(
            (p for p in out_dir.rglob("*") if p.is_file()),
            key=lambda p: p.relative_to(out_dir).as_posix(),
        )
        with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            for fp in all_files:
                rel = f"{ARTIFACT_NAME}/{fp.relative_to(out_dir).as_posix()}"
                zi = zipfile.ZipInfo(rel, date_time=(1980, 1, 1, 0, 0, 0))
                zi.compress_type = zipfile.ZIP_DEFLATED
                zi.external_attr = 0o100644 << 16
                zf.writestr(zi, fp.read_bytes())
        summary["zip"] = str(zip_path)
        summary["zipSha256"] = sha256_file(zip_path)
    print(json.dumps(summary, indent=2))


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(description="09D official recipe validator, index builder, and declarative deployer")
    sub = p.add_subparsers(dest="command", required=True)

    bi = sub.add_parser("build-index", help="Regenerate canonical recipes/index.json")
    bi.set_defaults(func=cmd_build_index)

    dp = sub.add_parser("deploy", help="Provision a clean validated server profile from a recipe")
    dp.add_argument("--recipe", required=True, choices=[m["id"] for m in RECIPE_CATALOG])
    dp.add_argument("--output", required=True)
    dp.add_argument("--cli", default=None)
    dp.add_argument("--override", action="append", default=[])
    dp.set_defaults(func=cmd_deploy)

    va = sub.add_parser("verify-all", help="Validate all recipes, settings, locks, index, and clean/repeated deployments")
    va.add_argument("--cli", default=None)
    va.add_argument("--sdk", default=None)
    va.set_defaults(func=cmd_verify_all)

    pk = sub.add_parser("package", help="Build offline deterministic recipe bundle (forma-recipes-1.0.0)")
    pk.add_argument("--cli", default=None)
    pk.add_argument("--output", required=True)
    pk.add_argument("--zip", default=None)
    pk.add_argument("--overwrite", action="store_true")
    pk.set_defaults(func=cmd_package)
    return p


if __name__ == "__main__":
    parsed = build_parser().parse_args()
    parsed.func(parsed)

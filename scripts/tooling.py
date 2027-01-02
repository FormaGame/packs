#!/usr/bin/env python3
"""Shared Forma Framework 1.0.0 compatibility constants, canonical encoding, and trusted CLI resolution.

Addresses 09C P1, P2, and P3:
- P1: Never silently execute an unrelated global `forma` / `forma.exe` from PATH.
      Require an explicit file path (--cli or FORMA_CLI) or a co-located trusted binary,
      and verify `--version` reports Framework `forma 1.0.0`.
- P2: Centralize authoritative 09D SDK, 09C Forma, CLI, and Manager baseline revisions.
- P3: Fail closed when a CLI binary is incompatible with the 09D SDK fingerprint.
"""

import hashlib
import json
import os
from pathlib import Path
import re
import subprocess

FRAMEWORK_VERSION = "1.0.0"
SDK_VERSION = "1.0.0"
SDK_COMMIT = "428e49afaa91c4aca8e7aeafe2b2f513f767ea7c"
SDK_FINGERPRINT = "9e61eba9e25d79c743fd0e36f8ee3e64a504a254502be7f50c47404893e93bb5"
CLI_COMMIT = "f28eb78fcfc94c678314f47421b70a1e26fc9919"  # 09E committed CLI (09D fingerprint 9e61eba9...)
FORMA_COMMIT = "0e25df4cab87d5205506eb9292004e5dfbb5f747"  # 09C acceptance receipt (Shipping binaries: 23373c38)
FORMA_SHIPPING_COMMIT = "23373c38ce2f76f20d30db7be016dd8a7badc47c"
MANAGER_COMMIT = "afd0e247a2bf7e1aa0f94364e3723fa8f3ae04a2"

VERSION_RE = re.compile(r"^forma\s+1\.0\.0(?:\s|$)")


def canonical_json_bytes(value) -> bytes:
    """Encode JSON using SDK 09D package.encode rules (sorted keys, 2-space indent, ASCII escapes, LF, no BOM)."""
    return (json.dumps(value, indent=2, sort_keys=True, ensure_ascii=True) + "\n").encode("utf-8")


def canonical_digest(value) -> str:
    return hashlib.sha256(canonical_json_bytes(value)).hexdigest()


def _has_path_separator(raw: str) -> bool:
    return ("/" in raw) or ("\\" in raw) or (len(raw) >= 2 and raw[1] == ":")


def _verify_cli_binary(path: Path) -> str:
    resolved = path.resolve()
    if not resolved.is_file():
        raise SystemExit(f"Trusted Forma CLI executable not found: {resolved}")
    try:
        proc = subprocess.run(
            [str(resolved), "--version"],
            capture_output=True,
            text=True,
            timeout=15,
        )
    except OSError as exc:
        raise SystemExit(f"Failed to execute Forma CLI '{resolved}': {exc}") from exc
    output = (proc.stdout or proc.stderr or "").strip()
    if proc.returncode != 0 or not VERSION_RE.match(output):
        raise SystemExit(
            f"Refusing incompatible Forma CLI '{resolved}': expected 'forma 1.0.0', got {output!r} (exit {proc.returncode}). "
            "Pass an explicit Framework 1.0.0 CLI path via --cli or FORMA_CLI."
        )
    return str(resolved)


def resolve_trusted_cli(cli_arg: str = None, *, root_dir: Path = None) -> str:
    """Resolve an explicit trusted Framework 1.0.0 CLI executable without searching global PATH."""
    base = root_dir.resolve() if root_dir else Path(__file__).resolve().parents[1]

    if cli_arg is not None and cli_arg.strip() != "":
        raw = cli_arg.strip()
        if not _has_path_separator(raw):
            colocated = base / raw
            if colocated.is_file():
                return _verify_cli_binary(colocated)
            raise SystemExit(
                f"Refusing bare command name {raw!r} (global PATH lookup is disabled to prevent running an unrelated executable). "
                "Pass an explicit file path via --cli /path/to/forma or set FORMA_CLI."
            )
        return _verify_cli_binary(Path(raw))

    env_cli = os.environ.get("FORMA_CLI", "").strip()
    if env_cli:
        if not _has_path_separator(env_cli):
            raise SystemExit(
                f"Refusing bare FORMA_CLI value {env_cli!r}; set FORMA_CLI to an explicit executable file path."
            )
        return _verify_cli_binary(Path(env_cli))

    candidates = [
        base / "forma.exe",
        base / "forma",
        base / ".cli" / "target" / "release" / "forma.exe",
        base / ".cli" / "target" / "release" / "forma",
        base / ".cli" / "target" / "debug" / "forma.exe",
        base / ".cli" / "target" / "debug" / "forma",
    ]
    for candidate in candidates:
        if candidate.is_file():
            return _verify_cli_binary(candidate)

    raise SystemExit(
        "No explicit trusted Forma 1.0.0 CLI executable found (global PATH lookup is disabled). "
        "Pass --cli /path/to/forma or set FORMA_CLI."
    )


def verify_cli_accepts_sdk(cli: str, sdk_dir: Path, data_dir: Path) -> None:
    """Verify the resolved CLI accepts the authoritative 09D SDK (fail closed on mismatch)."""
    runtime_json = json.loads((sdk_dir / "compatibility" / "runtime.json").read_text(encoding="utf-8"))
    actual_fp = runtime_json.get("fingerprint")
    if actual_fp != SDK_FINGERPRINT:
        raise RuntimeError(
            f"SDK fingerprint mismatch at {sdk_dir}: got {actual_fp!r}, expected 09D fingerprint {SDK_FINGERPRINT!r}"
        )
    env = dict(os.environ)
    env["FORMA_DATA_DIR"] = str(data_dir)
    proc = subprocess.run(
        [cli, "--offline", "sdk", "install", "--path", str(sdk_dir)],
        cwd=str(data_dir.parent),
        env=env,
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        raise RuntimeError(
            f"CLI '{cli}' rejected the authoritative 09D SDK ({SDK_FINGERPRINT}). "
            f"Do not continue with an incompatible CLI; pin a verified 09E CLI build.\n"
            f"STDOUT:\n{proc.stdout}\nSTDERR:\n{proc.stderr}"
        )

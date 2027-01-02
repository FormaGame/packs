#!/usr/bin/env python3
"""Offline verification, split-archive auditing, profile sealing, and bundling for fixtures/voting."""

import argparse
import csv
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

SDK_VERSION = tooling.SDK_VERSION
SDK_COMMIT = tooling.SDK_COMMIT
SDK_DISTRIBUTION_COMMIT = tooling.SDK_COMMIT
SDK_FINGERPRINT = tooling.SDK_FINGERPRINT
CLI_COMMIT = tooling.CLI_COMMIT
FORMA_COMMIT = tooling.FORMA_COMMIT
ARTIFACT_NAME = "forma-voting-test-1.0.0"
SERVER_ONLY_MARKER = "demo.voting:server-only-marker:08p"

# Subset of the 125 implemented Unreal bindings (FormaGame/forma Docs/RuntimeCoverage.md)
# used by fixtures/voting, mapped to their exact required SDK capability.
IMPLEMENTED_VOTING_APIS = {
    "Commands.Register": "commands",
    "Commands.Unregister": "commands",
    "Config.Get": "config.read",
    "Config.Has": "config.read",
    "Log.Error": "log",
    "Log.Info": "log",
    "Log.Warn": "log",
    "NativeEvents.Subscribe": "native.observe",
    "Network.Broadcast": "network.server",
    "Network.GetStats": "network.receive",
    "Network.On": "network.receive",
    "Network.Request": "network.client",
    "Network.Send": "network.client",
    "Network.SendTo": "network.server",
    "Permissions.Has": "permissions.check",
    "Permissions.HasRole": "permissions.check",
    "Resources.GetCurrent": "resources",
    "Resources.OnStart": "resources",
    "Resources.OnStop": "resources",
    "Runtime.GetInfo": "runtime.read",
    "Server.GetConfig": "server.read",
    "Server.GetInfo": "server.read",
    "Server.OnConnection": "server.read",
    "Session.Get": "session.read",
    "Session.OnChange": "session.read",
    "State.BatchSet": "state.write",
    "State.CompareAndSet": "state.write",
    "State.Delete": "state.write",
    "State.Get": "state.read",
    "State.GetScoped": "state.read",
    "State.ListKeys": "state.read",
    "State.Set": "state.write",
    "State.SetScoped": "state.write",
    "State.Subscribe": "state.read",
    "State.SubscribeScoped": "state.read",
    "Subscriptions.Unsubscribe": "subscriptions.remove",
    "Tasks.Cancel": "tasks",
    "Timers.Clear": "timers",
    "Timers.SetTimeout": "timers",
}

PRIMITIVE_TYPES = {"string", "integer", "number", "boolean"}
RESERVED_FIELDS = {"sender", "requestId"}
ROUTE_NAME_RE = re.compile(r"^[a-zA-Z_][a-zA-Z0-9_.-]*$")
FIELD_NAME_RE = re.compile(r"^[a-zA-Z_][a-zA-Z0-9_]*$")
UUID_RE = re.compile(r"^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$")


def find_repo_root() -> Path:
    here = Path(__file__).resolve()
    for parent in here.parents:
        if (parent / "fixtures" / "voting" / "server.toml").is_file():
            return parent
    return here.parents[1]


def find_voting_source() -> Path:
    here = Path(__file__).resolve()
    for parent in here.parents:
        candidate = parent / "fixtures" / "voting"
        if (candidate / "server.toml").is_file():
            return candidate
        if (parent / "voting" / "server.toml").is_file():
            return parent / "voting"
        if (parent / "profile" / "server.toml").is_file():
            return parent / "profile"
    raise SystemExit("Could not locate fixtures/voting directory.")


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> str:
    return sha256_bytes(path.read_bytes())


def write_lf(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    payload = text.replace("\r\n", "\n").replace("\r", "\n").encode("utf-8")
    fd, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", suffix=".tmp", dir=str(path.parent))
    tmp_path = Path(tmp_name)
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(payload)
            handle.flush()
        os.replace(tmp_path, path)
    except Exception:
        try:
            tmp_path.unlink()
        except OSError:
            pass
        raise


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


def current_windows_identity() -> tuple:
    """Return (account_name, sid) for the current Windows process via whoami."""
    proc = subprocess.run(
        ["whoami", "/user", "/fo", "csv", "/nh"],
        capture_output=True,
        text=True,
        check=True,
    )
    rows = [row for row in csv.reader(proc.stdout.splitlines()) if len(row) >= 2]
    if not rows or not rows[0][1].strip().startswith("S-1-"):
        raise RuntimeError(f"Could not resolve current Windows user SID from whoami: {proc.stdout!r}")
    return rows[0][0].strip(), rows[0][1].strip()


def current_windows_sid() -> str:
    return current_windows_identity()[1]


def build_windows_private_sddl(sid: str, *, is_dir: bool) -> str:
    """Build exact protected operator-only SDDL matching Forma CLI's platform::private checks.

    Directories receive ContainerInherit + ObjectInherit (OICI) FullControl (FA).
    Regular files receive explicit FullControl (FA) with NO inheritance flags so
    files never get directory-only inheritance flags or empty protected DACLs.
    """
    if not sid or not sid.startswith("S-1-"):
        raise ValueError(f"Invalid Windows SID: {sid!r}")
    if is_dir:
        return f"D:P(A;OICI;FA;;;{sid})"
    return f"D:P(A;;FA;;;{sid})"


def _clear_windows_readonly_attr(path: Path) -> None:
    import ctypes
    from ctypes import wintypes

    FILE_ATTRIBUTE_READONLY = 0x1
    INVALID_FILE_ATTRIBUTES = 0xFFFFFFFF

    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel32.GetFileAttributesW.argtypes = [wintypes.LPCWSTR]
    kernel32.GetFileAttributesW.restype = wintypes.DWORD
    kernel32.SetFileAttributesW.argtypes = [wintypes.LPCWSTR, wintypes.DWORD]
    kernel32.SetFileAttributesW.restype = wintypes.BOOL

    attrs = kernel32.GetFileAttributesW(str(path))
    if attrs == INVALID_FILE_ATTRIBUTES:
        err = ctypes.get_last_error()
        raise OSError(err, f"GetFileAttributesW failed (win32 error {err})", str(path))
    if attrs & FILE_ATTRIBUTE_READONLY:
        if not kernel32.SetFileAttributesW(str(path), attrs & ~FILE_ATTRIBUTE_READONLY):
            err = ctypes.get_last_error()
            raise OSError(err, f"SetFileAttributesW failed clearing READONLY (win32 error {err})", str(path))


def _apply_windows_private_acl(path: Path, sddl: str) -> None:
    """Atomically replace a file or directory DACL using Win32 SetNamedSecurityInfoW."""
    import ctypes
    from ctypes import wintypes

    SDDL_REVISION_1 = 1
    SE_FILE_OBJECT = 1
    DACL_SECURITY_INFORMATION = 0x00000004
    PROTECTED_DACL_SECURITY_INFORMATION = 0x80000000

    advapi32 = ctypes.WinDLL("advapi32", use_last_error=True)
    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)

    advapi32.ConvertStringSecurityDescriptorToSecurityDescriptorW.argtypes = [
        wintypes.LPCWSTR,
        wintypes.DWORD,
        ctypes.POINTER(ctypes.c_void_p),
        ctypes.POINTER(wintypes.ULONG),
    ]
    advapi32.ConvertStringSecurityDescriptorToSecurityDescriptorW.restype = wintypes.BOOL

    advapi32.GetSecurityDescriptorDacl.argtypes = [
        ctypes.c_void_p,
        ctypes.POINTER(wintypes.BOOL),
        ctypes.POINTER(ctypes.c_void_p),
        ctypes.POINTER(wintypes.BOOL),
    ]
    advapi32.GetSecurityDescriptorDacl.restype = wintypes.BOOL

    advapi32.SetNamedSecurityInfoW.argtypes = [
        wintypes.LPWSTR,
        wintypes.DWORD,
        wintypes.DWORD,
        ctypes.c_void_p,
        ctypes.c_void_p,
        ctypes.c_void_p,
        ctypes.c_void_p,
    ]
    advapi32.SetNamedSecurityInfoW.restype = wintypes.DWORD

    kernel32.LocalFree.argtypes = [ctypes.c_void_p]
    kernel32.LocalFree.restype = ctypes.c_void_p

    sd = ctypes.c_void_p()
    if not advapi32.ConvertStringSecurityDescriptorToSecurityDescriptorW(
        sddl, SDDL_REVISION_1, ctypes.byref(sd), None
    ):
        err = ctypes.get_last_error()
        raise OSError(err, f"ConvertStringSecurityDescriptorToSecurityDescriptorW failed ({err}) for {sddl}", str(path))
    try:
        dacl_present = wintypes.BOOL()
        dacl_defaulted = wintypes.BOOL()
        dacl = ctypes.c_void_p()
        if (
            not advapi32.GetSecurityDescriptorDacl(
                sd, ctypes.byref(dacl_present), ctypes.byref(dacl), ctypes.byref(dacl_defaulted)
            )
            or not dacl_present.value
            or not dacl.value
        ):
            err = ctypes.get_last_error()
            raise OSError(err, f"GetSecurityDescriptorDacl failed ({err}) for {sddl}", str(path))

        status = advapi32.SetNamedSecurityInfoW(
            str(path),
            SE_FILE_OBJECT,
            DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION,
            None,
            None,
            dacl,
            None,
        )
        if status != 0:
            raise OSError(status, f"SetNamedSecurityInfoW failed (win32 error {status}) for {sddl}", str(path))
    finally:
        if sd.value:
            kernel32.LocalFree(sd)


def _decode_windows_attributes(attrs: int) -> list:
    mapping = (
        (0x1, "READONLY"),
        (0x2, "HIDDEN"),
        (0x4, "SYSTEM"),
        (0x10, "DIRECTORY"),
        (0x20, "ARCHIVE"),
        (0x80, "NORMAL"),
        (0x400, "REPARSE_POINT"),
    )
    return [name for bit, name in mapping if attrs & bit]


def _decode_ace_flags(flags: int) -> list:
    mapping = (
        (0x01, "OBJECT_INHERIT"),
        (0x02, "CONTAINER_INHERIT"),
        (0x04, "NO_PROPAGATE_INHERIT"),
        (0x08, "INHERIT_ONLY"),
        (0x10, "INHERITED"),
    )
    return [name for bit, name in mapping if flags & bit]


def inspect_windows_acl(path: Path, *, expected_sid: str, current_identity: str) -> dict:
    """Inspect a Windows file/directory security descriptor and read accessibility without printing contents."""
    import ctypes
    from ctypes import wintypes

    SE_FILE_OBJECT = 1
    OWNER_SECURITY_INFORMATION = 0x00000001
    DACL_SECURITY_INFORMATION = 0x00000004
    SE_DACL_PROTECTED = 0x1000
    ACL_SIZE_INFORMATION = 2
    INVALID_FILE_ATTRIBUTES = 0xFFFFFFFF

    class ACL_SIZE_INFO(ctypes.Structure):
        _fields_ = [
            ("AceCount", wintypes.DWORD),
            ("AclBytesInUse", wintypes.DWORD),
            ("AclBytesFree", wintypes.DWORD),
        ]

    class ACE_HEADER(ctypes.Structure):
        _fields_ = [
            ("AceType", ctypes.c_ubyte),
            ("AceFlags", ctypes.c_ubyte),
            ("AceSize", wintypes.WORD),
        ]

    class ACCESS_ACE(ctypes.Structure):
        _fields_ = [
            ("Header", ACE_HEADER),
            ("Mask", wintypes.DWORD),
            ("SidStart", wintypes.DWORD),
        ]

    advapi32 = ctypes.WinDLL("advapi32", use_last_error=True)
    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)

    kernel32.GetFileAttributesW.argtypes = [wintypes.LPCWSTR]
    kernel32.GetFileAttributesW.restype = wintypes.DWORD
    kernel32.LocalFree.argtypes = [ctypes.c_void_p]
    kernel32.LocalFree.restype = ctypes.c_void_p

    advapi32.GetNamedSecurityInfoW.argtypes = [
        wintypes.LPCWSTR,
        wintypes.DWORD,
        wintypes.DWORD,
        ctypes.POINTER(ctypes.c_void_p),
        ctypes.POINTER(ctypes.c_void_p),
        ctypes.POINTER(ctypes.c_void_p),
        ctypes.POINTER(ctypes.c_void_p),
        ctypes.POINTER(ctypes.c_void_p),
    ]
    advapi32.GetNamedSecurityInfoW.restype = wintypes.DWORD

    advapi32.ConvertSidToStringSidW.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_void_p)]
    advapi32.ConvertSidToStringSidW.restype = wintypes.BOOL

    advapi32.GetSecurityDescriptorControl.argtypes = [
        ctypes.c_void_p,
        ctypes.POINTER(wintypes.WORD),
        ctypes.POINTER(wintypes.DWORD),
    ]
    advapi32.GetSecurityDescriptorControl.restype = wintypes.BOOL

    advapi32.GetAclInformation.argtypes = [ctypes.c_void_p, ctypes.c_void_p, wintypes.DWORD, wintypes.DWORD]
    advapi32.GetAclInformation.restype = wintypes.BOOL

    advapi32.GetAce.argtypes = [ctypes.c_void_p, wintypes.DWORD, ctypes.POINTER(ctypes.c_void_p)]
    advapi32.GetAce.restype = wintypes.BOOL

    def sid_ptr_to_str(sid_ptr: int) -> str:
        raw_str = ctypes.c_void_p()
        if not sid_ptr or not advapi32.ConvertSidToStringSidW(sid_ptr, ctypes.byref(raw_str)):
            return "<unresolved-sid>"
        try:
            return ctypes.wstring_at(raw_str.value)
        finally:
            if raw_str.value:
                kernel32.LocalFree(raw_str)

    info = {
        "path": str(path),
        "isDir": path.is_dir(),
        "currentProcessIdentity": current_identity,
        "currentOperatorSid": expected_sid,
        "fileAttributes": [],
        "fileAttributesRaw": None,
        "canOpenForRead": False,
        "readError": None,
        "canInspectSecurityDescriptor": False,
        "securityDescriptorError": None,
        "ownerSid": None,
        "ownerMatchesOperator": False,
        "aclInheritanceProtected": None,
        "aces": [],
    }

    attrs = kernel32.GetFileAttributesW(str(path))
    if attrs != INVALID_FILE_ATTRIBUTES:
        info["fileAttributesRaw"] = hex(attrs)
        info["fileAttributes"] = _decode_windows_attributes(attrs)
    else:
        info["fileAttributesRaw"] = f"error:{ctypes.get_last_error()}"

    try:
        if path.is_dir():
            os.listdir(path)
        else:
            with open(path, "rb") as fh:
                fh.read(1)
        info["canOpenForRead"] = True
    except OSError as exc:
        info["readError"] = f"winerror={getattr(exc, 'winerror', None)} errno={exc.errno}: {exc.strerror}"

    owner = ctypes.c_void_p()
    dacl = ctypes.c_void_p()
    sd = ctypes.c_void_p()
    status = advapi32.GetNamedSecurityInfoW(
        str(path),
        SE_FILE_OBJECT,
        OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
        ctypes.byref(owner),
        None,
        ctypes.byref(dacl),
        None,
        ctypes.byref(sd),
    )
    if status != 0:
        info["securityDescriptorError"] = f"GetNamedSecurityInfoW failed with win32 error {status}"
        return info

    try:
        info["canInspectSecurityDescriptor"] = True
        owner_sid = sid_ptr_to_str(owner.value)
        info["ownerSid"] = owner_sid
        info["ownerMatchesOperator"] = owner_sid == expected_sid

        control = wintypes.WORD()
        revision = wintypes.DWORD()
        if advapi32.GetSecurityDescriptorControl(sd, ctypes.byref(control), ctypes.byref(revision)):
            info["aclInheritanceProtected"] = bool(control.value & SE_DACL_PROTECTED)

        if dacl.value:
            size_info = ACL_SIZE_INFO()
            if advapi32.GetAclInformation(dacl, ctypes.byref(size_info), ctypes.sizeof(size_info), ACL_SIZE_INFORMATION):
                for idx in range(size_info.AceCount):
                    ace_ptr = ctypes.c_void_p()
                    if not advapi32.GetAce(dacl, idx, ctypes.byref(ace_ptr)):
                        continue
                    ace = ctypes.cast(ace_ptr, ctypes.POINTER(ACCESS_ACE)).contents
                    sid_addr = ace_ptr.value + ACCESS_ACE.SidStart.offset
                    ace_type = {0: "ALLOW", 1: "DENY"}.get(ace.Header.AceType, f"TYPE_{ace.Header.AceType}")
                    flags_list = _decode_ace_flags(ace.Header.AceFlags)
                    info["aces"].append({
                        "type": ace_type,
                        "sid": sid_ptr_to_str(sid_addr),
                        "mask": hex(ace.Mask),
                        "flags": flags_list,
                        "isInherited": "INHERITED" in flags_list,
                    })
    finally:
        if sd.value:
            kernel32.LocalFree(sd)

    return info


def evaluate_windows_acl_diagnostics(report: dict) -> list:
    """Validate an inspect_windows_acl report against Forma CLI's private-profile rules."""
    FILE_ALL_ACCESS = 0x001F01FF
    errors = []
    if not report.get("canOpenForRead"):
        errors.append(f"cannot open for read ({report.get('readError')})")
    if not report.get("canInspectSecurityDescriptor"):
        errors.append(f"cannot inspect security descriptor ({report.get('securityDescriptorError')})")
        return errors
    if not report.get("ownerMatchesOperator"):
        errors.append(f"owner SID {report.get('ownerSid')} != operator SID {report.get('currentOperatorSid')}")
    if report.get("aclInheritanceProtected") is not True:
        errors.append("DACL inheritance is not protected")
    if "REPARSE_POINT" in report.get("fileAttributes", []):
        errors.append("unexpected Windows reparse point attribute")

    aces = report.get("aces", [])
    if not aces:
        errors.append("DACL has zero ACEs (empty protected DACL causes Access Denied)")
        return errors

    expected_sid = report.get("currentOperatorSid")
    operator_effective_full = False
    for ace in aces:
        ace_type = ace.get("type")
        ace_sid = ace.get("sid")
        flags = set(ace.get("flags", []))
        mask = int(ace.get("mask", "0x0"), 16)
        if ace_type != "ALLOW":
            errors.append(f"unexpected non-ALLOW ACE: {ace}")
            continue
        if ace_sid != expected_sid:
            errors.append(f"unexpected non-operator SID in DACL: {ace_sid}")
            continue
        if "INHERIT_ONLY" in flags:
            errors.append(f"inappropriate INHERIT_ONLY flag on ACE: {ace}")
            continue
        if report.get("isDir"):
            if not ({"OBJECT_INHERIT", "CONTAINER_INHERIT"} <= flags):
                errors.append(f"directory ACE missing OBJECT_INHERIT/CONTAINER_INHERIT flags: {ace}")
        else:
            if flags & {"OBJECT_INHERIT", "CONTAINER_INHERIT", "NO_PROPAGATE_INHERIT"}:
                errors.append(f"regular file ACE has directory-only inheritance flags: {ace}")
        if (mask & FILE_ALL_ACCESS) == FILE_ALL_ACCESS:
            operator_effective_full = True

    if not operator_effective_full:
        errors.append("operator SID lacks effective FullControl (0x1f01ff)")
    return errors


def verify_windows_profile_permissions(profile_dir: Path, *, has_experience: bool = True) -> list:
    """Inspect and assert effective Windows ACLs across the profile before `forma server validate`."""
    if os.name != "nt":
        return []
    identity, sid = current_windows_identity()
    targets = [
        profile_dir,
        profile_dir / "server.toml",
    ]
    exp_dir = profile_dir / "experience"
    op_dir = profile_dir / "operator"
    if has_experience or exp_dir.exists():
        targets.append(exp_dir)
    if has_experience or op_dir.exists():
        targets.append(op_dir)
    lock_file = exp_dir / "forma.lock"
    if lock_file.exists():
        targets.append(lock_file)
    if op_dir.is_dir():
        for nested in sorted(op_dir.rglob("*")):
            if nested.is_file():
                targets.append(nested)

    reports = []
    failures = []
    for target in targets:
        rep = inspect_windows_acl(target, expected_sid=sid, current_identity=identity)
        reports.append(rep)
        problems = evaluate_windows_acl_diagnostics(rep)
        if problems:
            failures.append({
                "path": str(target),
                "failingOperation": "verify_windows_profile_permissions",
                "problems": problems,
                "diagnostics": rep,
            })
    if failures:
        raise RuntimeError(
            "Windows profile permission pre-check failed before `forma server validate`:\n"
            + json.dumps(failures, indent=2)
        )
    return reports


def enforce_private_permissions(profile_dir: Path) -> None:
    """Apply owner-only permissions on POSIX and Windows so `forma server validate` accepts the profile."""
    if os.name == "posix":
        os.chmod(profile_dir, 0o700)
        for p in sorted(profile_dir.rglob("*")):
            if p.is_dir():
                os.chmod(p, 0o700)
            elif p.is_file():
                os.chmod(p, 0o600)
    elif os.name == "nt":
        sid = current_windows_sid()
        dir_sddl = build_windows_private_sddl(sid, is_dir=True)
        file_sddl = build_windows_private_sddl(sid, is_dir=False)

        # Apply protected directory ACLs top-down first so traversal and inheritance stay valid.
        all_paths = list(profile_dir.rglob("*"))
        dirs = [profile_dir] + sorted(
            (p for p in all_paths if p.is_dir()),
            key=lambda p: len(p.parts),
        )
        files = sorted(
            (p for p in all_paths if p.is_file()),
            key=lambda p: p.as_posix(),
        )
        for d in dirs:
            _apply_windows_private_acl(d, dir_sddl)
        for f in files:
            _clear_windows_readonly_attr(f)
            _apply_windows_private_acl(f, file_sddl)


def assert_server_validate_rejection(
    raw_stdout: str,
    *,
    expected_code: str,
    required_substrings: tuple,
    forbidden_substrings: tuple = ("without elevation", "restrict profile folder", "operator acl", "operator sid"),
    label: str = "server validate negative check",
) -> dict:
    """Verify a negative `forma server validate --json` failed for the intended validation reason."""
    try:
        payload = json.loads(raw_stdout)
    except json.JSONDecodeError as exc:
        raise RuntimeError(f"{label}: expected JSON response, got: {raw_stdout!r}") from exc
    if payload.get("ok") is not False:
        raise RuntimeError(f"{label}: expected ok=false, got: {payload}")
    actual_code = payload.get("code")
    if actual_code != expected_code:
        raise RuntimeError(f"{label}: expected code={expected_code!r}, got {actual_code!r} ({payload})")
    error_text = str(payload.get("error", ""))
    lower_err = error_text.lower()
    for bad in forbidden_substrings:
        if bad.lower() in lower_err:
            raise RuntimeError(f"{label}: rejected for unrelated environment/security error ({bad!r}): {payload}")
    for req in required_substrings:
        if req.lower() not in lower_err:
            raise RuntimeError(f"{label}: error missing expected reason {req!r}: {payload}")
    return payload


def validate_network_json(doc: dict) -> None:
    if not isinstance(doc, dict) or set(doc.keys()) != {"schema", "routes"} or doc["schema"] != 1:
        raise ValueError("network.json must have schema=1 and routes object")
    routes = doc["routes"]
    if not isinstance(routes, dict) or "demo.voting" not in routes:
        raise ValueError("network.json must declare demo.voting routes")
    res_routes = routes["demo.voting"]
    if not isinstance(res_routes, dict) or not set(res_routes.keys()) <= {"toServer", "toClient"}:
        raise ValueError("Unexpected direction keys in demo.voting routes")
    for direction, topics in res_routes.items():
        if not isinstance(topics, dict):
            raise ValueError(f"{direction} must be an object")
        for topic, spec in topics.items():
            if not ROUTE_NAME_RE.fullmatch(topic):
                raise ValueError(f"Invalid route topic: {topic}")
            kind = spec.get("kind")
            if kind == "post":
                if set(spec.keys()) != {"kind", "fields"}:
                    raise ValueError(f"Post route {topic} must have exact keys kind, fields")
                field_maps = [spec["fields"]]
            elif kind == "request":
                if set(spec.keys()) != {"kind", "fields", "reply"}:
                    raise ValueError(f"Request route {topic} must have exact keys kind, fields, reply")
                field_maps = [spec["fields"], spec["reply"]]
            else:
                raise ValueError(f"Unsupported route kind for {topic}: {kind}")
            for fmap in field_maps:
                if not isinstance(fmap, dict) or len(fmap) > 64:
                    raise ValueError(f"Invalid fields map in route {topic}")
                for fname, ftype in fmap.items():
                    if fname in RESERVED_FIELDS:
                        raise ValueError(f"Reserved field '{fname}' forbidden in route {topic}")
                    if not FIELD_NAME_RE.fullmatch(fname) or ftype not in PRIMITIVE_TYPES:
                        raise ValueError(f"Invalid field {fname}:{ftype} in route {topic}")


def validate_access_json(doc: dict) -> None:
    if not isinstance(doc, dict) or set(doc.keys()) != {"version", "everyone", "players"} or doc["version"] != 1:
        raise ValueError("access.json must have exact keys version=1, everyone, players")
    everyone = doc["everyone"]
    if not isinstance(everyone, dict) or set(everyone.keys()) != {"allow", "deny", "roles"}:
        raise ValueError("access.json everyone must have exact keys allow, deny, roles")
    if "voting.admin" in everyone["allow"] or "voting.admin" in everyone["roles"]:
        raise ValueError("Ordinary players (everyone) must never be granted voting.admin")
    if "voting.vote" not in everyone["allow"]:
        raise ValueError("access.json everyone.allow must include voting.vote")
    players = doc["players"]
    if not isinstance(players, dict):
        raise ValueError("access.json players must be an object")
    for pid, entry in players.items():
        if not UUID_RE.fullmatch(pid):
            raise ValueError(f"Invalid player UUID in access.json: {pid}")
        if not isinstance(entry, dict) or set(entry.keys()) != {"allow", "deny", "roles"}:
            raise ValueError(f"Invalid player entry in access.json for {pid}")


def validate_config_files(operator_dir: Path) -> None:
    cfg_dir = operator_dir / "config" / "demo.voting"
    rules = json.loads((cfg_dir / "rules.json").read_text(encoding="utf-8"))
    defaults = json.loads((cfg_dir / "defaults.json").read_text(encoding="utf-8"))
    server_cfg = json.loads((cfg_dir / "server.json").read_text(encoding="utf-8"))
    if rules.get("rules", {}).get("voting.audit_tag", {}).get("visibility") != "server":
        raise ValueError("voting.audit_tag must have visibility='server' in rules.json")
    if "audit_tag" in defaults.get("values", {}).get("voting", {}):
        raise ValueError("Server-only voting.audit_tag must never appear in defaults.json")
    if "audit_tag" not in server_cfg.get("values", {}).get("voting", {}):
        raise ValueError("voting.audit_tag must be defined in server.json")


def static_contract_audit(voting_src: Path, sdk_dir: Path = None) -> dict:
    """Verify every Forma.* call in demo.voting is implemented in Unreal and matches minimal per-role grants."""
    api_namespaces = None
    known_caps = None
    if sdk_dir:
        runtime_json = json.loads((sdk_dir / "compatibility" / "runtime.json").read_text(encoding="utf-8"))
        if runtime_json.get("fingerprint") != SDK_FINGERPRINT:
            raise RuntimeError(f"SDK fingerprint mismatch: {runtime_json.get('fingerprint')} != {SDK_FINGERPRINT}")
        api_json = json.loads((sdk_dir / "schemas" / "api.json").read_text(encoding="utf-8"))
        api_namespaces = {ns: {fn["name"] for fn in funcs} for ns, funcs in api_json["namespaces"].items()}
        known_caps = set(json.loads((sdk_dir / "contract" / "v1" / "compatibility" / "capabilities.json").read_text(encoding="utf-8")))

    pkg_dir = voting_src / "experience" / "packages" / "voting"
    manifest = (pkg_dir / "package.toml").read_text(encoding="utf-8")
    if 'runtime = "^1.0.0"' not in manifest:
        raise RuntimeError('demo.voting package.toml missing runtime = "^1.0.0"')
    m = re.search(r"capabilities\s*=\s*\[([^\]]*)\]", manifest, re.S)
    if not m:
        raise RuntimeError("demo.voting package.toml missing capabilities")
    declared_caps = set(re.findall(r'"([^"]+)"', m.group(1)))
    if known_caps is not None:
        unknown = declared_caps - known_caps
        if unknown:
            raise RuntimeError(f"demo.voting declares unknown SDK capabilities: {sorted(unknown)}")

    call_re = re.compile(r"\bForma\.([A-Za-z_][A-Za-z0-9_]*)\.([A-Za-z_][A-Za-z0-9_]*)\b")
    role_calls = {"shared": set(), "client": set(), "server": set()}
    role_caps = {"shared": set(), "client": set(), "server": set()}

    for role in ("shared", "client", "server"):
        for lua_file in sorted((pkg_dir / role).glob("*.lua")):
            text = lua_file.read_text(encoding="utf-8")
            for ns, fn in call_re.findall(text):
                full = f"{ns}.{fn}"
                if full not in IMPLEMENTED_VOTING_APIS:
                    raise RuntimeError(f"{lua_file} calls unverified/unsupported API: Forma.{full}")
                if api_namespaces is not None and fn not in api_namespaces.get(ns, set()):
                    raise RuntimeError(f"{lua_file} calls unknown SDK API: Forma.{full}")
                role_calls[role].add(full)
                role_caps[role].add(IMPLEMENTED_VOTING_APIS[full])

    if role_calls["shared"]:
        raise RuntimeError(f"shared/ scripts must remain pure without Forma.* calls: {sorted(role_calls['shared'])}")

    union_caps = role_caps["client"] | role_caps["server"]
    if declared_caps != union_caps:
        raise RuntimeError(
            f"package.toml capabilities mismatch: missing={sorted(union_caps - declared_caps)} extra={sorted(declared_caps - union_caps)}"
        )

    security = json.loads((voting_src / "operator" / "security.json").read_text(encoding="utf-8"))
    res_sec = security["resources"]["demo.voting"]
    client_allow = set(res_sec["client"]["allow"])
    server_allow = set(res_sec["server"]["allow"])
    if client_allow != role_caps["client"]:
        raise RuntimeError(f"security.json client.allow mismatch: {sorted(client_allow)} != {sorted(role_caps['client'])}")
    if server_allow != role_caps["server"]:
        raise RuntimeError(f"security.json server.allow mismatch: {sorted(server_allow)} != {sorted(role_caps['server'])}")
    if "state.write" in client_allow or "network.receive" in client_allow or "server.read" in client_allow:
        raise RuntimeError("Client policy must never receive server-only capabilities")
    if "commands" in server_allow or "network.client" in server_allow:
        raise RuntimeError("Server policy must never receive client-only capabilities")

    validate_network_json(json.loads((voting_src / "operator" / "network.json").read_text(encoding="utf-8")))
    validate_access_json(json.loads((voting_src / "operator" / "access.json").read_text(encoding="utf-8")))
    validate_config_files(voting_src / "operator")

    return {
        "clientCalls": sorted(role_calls["client"]),
        "serverCalls": sorted(role_calls["server"]),
        "clientCapabilities": sorted(client_allow),
        "serverCapabilities": sorted(server_allow),
        "declaredCapabilities": sorted(declared_caps),
    }


def verify_split_archives(archive_dir: Path) -> dict:
    """Verify full, client, and server .forma archives enforce strict role separation."""
    full_path = archive_dir / "demo.voting-1.0.0.forma"
    client_path = archive_dir / "demo.voting-1.0.0-client.forma"
    server_path = archive_dir / "demo.voting-1.0.0-server.forma"
    for p in (full_path, client_path, server_path):
        if not p.is_file():
            raise RuntimeError(f"Missing expected split archive: {p}")

    def read_zip(path: Path) -> dict:
        with zipfile.ZipFile(path, "r") as zf:
            return {name: zf.read(name) for name in zf.namelist()}

    full_entries = read_zip(full_path)
    client_entries = read_zip(client_path)
    server_entries = read_zip(server_path)

    # Full archive checks
    for required in ("package.toml", "shared/config.lua", "client/main.lua", "server/marker.lua", "server/main.lua"):
        if required not in full_entries:
            raise RuntimeError(f"Full archive missing {required}")
    if SERVER_ONLY_MARKER.encode() not in full_entries["server/marker.lua"]:
        raise RuntimeError("Full archive server/marker.lua missing verification marker")

    # Client archive checks (STRICT isolation: zero server files, zero marker bytes, zero operator config!)
    expected_client = {"package.toml", "shared/config.lua", "client/main.lua"}
    if set(client_entries.keys()) != expected_client:
        raise RuntimeError(f"Unexpected client archive entries: {sorted(client_entries.keys())}")
    client_manifest = client_entries["package.toml"].decode("utf-8")
    if 'artifact_role = "client"' not in client_manifest:
        raise RuntimeError("Client archive manifest missing artifact_role = 'client'")
    for name, data in client_entries.items():
        if name.startswith("server/") or "operator/" in name or name.endswith("server.json"):
            raise RuntimeError(f"Server/private entry leaked into client archive: {name}")
        if SERVER_ONLY_MARKER.encode() in data or b"VotingServerMarker" in data:
            raise RuntimeError(f"Server-only marker leaked into client archive entry: {name}")

    # Server archive checks (zero client files, includes server marker + main + shared)
    expected_server = {"package.toml", "shared/config.lua", "server/marker.lua", "server/main.lua"}
    if set(server_entries.keys()) != expected_server:
        raise RuntimeError(f"Unexpected server archive entries: {sorted(server_entries.keys())}")
    server_manifest = server_entries["package.toml"].decode("utf-8")
    if 'artifact_role = "server"' not in server_manifest:
        raise RuntimeError("Server archive manifest missing artifact_role = 'server'")
    if SERVER_ONLY_MARKER.encode() not in server_entries["server/marker.lua"]:
        raise RuntimeError("Server archive server/marker.lua missing verification marker")

    return {
        "demo.voting-1.0.0.forma": sha256_file(full_path),
        "demo.voting-1.0.0-client.forma": sha256_file(client_path),
        "demo.voting-1.0.0-server.forma": sha256_file(server_path),
        "clientEntries": sorted(client_entries.keys()),
        "serverEntries": sorted(server_entries.keys()),
        "fullEntries": sorted(full_entries.keys()),
        "serverMarkerExcludedFromClient": True,
    }


def seal_server_toml(profile_dir: Path) -> str:
    """Recompute lockSha256, [operator], and [operator.files] SHA-256 digests in server.toml."""
    server_toml = profile_dir / "server.toml"
    lock_file = profile_dir / "experience" / "forma.lock"
    op_dir = profile_dir / "operator"
    if not lock_file.is_file():
        raise SystemExit(f"Missing experience/forma.lock in {profile_dir}; install experience first.")
    lock_sha = sha256_file(lock_file)
    net_sha = sha256_file(op_dir / "network.json")
    sec_sha = sha256_file(op_dir / "security.json")
    acc_sha = sha256_file(op_dir / "access.json")

    extras = {}
    for file_path in sorted(p for p in op_dir.rglob("*") if p.is_file()):
        rel = file_path.relative_to(op_dir).as_posix()
        if rel in ("network.json", "security.json", "access.json"):
            continue
        extras[rel] = sha256_file(file_path)

    text = server_toml.read_text(encoding="utf-8")
    text = re.sub(r'lockSha256 = "[a-f0-9]{64}"', f'lockSha256 = "{lock_sha}"', text, count=1)
    text = re.sub(r'network = "[a-f0-9]{64}"', f'network = "{net_sha}"', text, count=1)
    text = re.sub(r'security = "[a-f0-9]{64}"', f'security = "{sec_sha}"', text, count=1)
    text = re.sub(r'access = "[a-f0-9]{64}"', f'access = "{acc_sha}"', text, count=1)

    extra_lines = "\n".join(f'"{k}" = "{v}"' for k, v in sorted(extras.items()))
    replacement = f"[operator.files]\n{extra_lines}\n\n[logging]"
    text, count = re.subn(r"\[operator\.files\].*?\[logging\]", replacement, text, count=1, flags=re.S)
    if count != 1:
        raise RuntimeError("Could not update [operator.files] block in server.toml")
    write_lf(server_toml, text)
    return sha256_file(server_toml)


def copy_voting_profile(src: Path, dst: Path) -> None:
    dst.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(src / "server.toml", dst / "server.toml")
    shutil.copytree(src / "operator", dst / "operator", ignore=shutil.ignore_patterns(".DS_Store"))
    shutil.copytree(
        src / "experience",
        dst / "experience",
        ignore=shutil.ignore_patterns("dist", ".forma", "resources", "forma.lock", ".DS_Store"),
    )


def render_windows_runbook() -> str:
    return f"""# Windows Dedicated Server Runbook - `{ARTIFACT_NAME}`

- **Scope:** Server-authoritative multiplayer voting experience (`demo.voting`). **Not a published official `forma.*` pack and not a production release.**
- **Reviewed baseline:**
  - SDK: `{SDK_COMMIT}` (distribution `{SDK_DISTRIBUTION_COMMIT}`, canonical fingerprint `{SDK_FINGERPRINT}`)
  - CLI: `{CLI_COMMIT}`
  - Unreal runtime (`FormaGame/forma`): `{FORMA_COMMIT}`
- **Boundary:** Automated CI checks verify offline manifests, server profile validation, split-package isolation, and simulated Lua behavior (`tests/voting_behavior.lua`). Real Unreal dedicated-server multiplayer execution is verified on Windows using this bundle.
- **Identity note (pending 08G):** Until verified account identity lands in 08G, player IDs come from local development admission (`data/players.json`) and do not provide permanent account-level sybil protection.

## 1. Verify Bundle Checksums

```powershell
cd C:\\Work\\{ARTIFACT_NAME}
Get-Content checksums.sha256 | ForEach-Object {{
    $expected, $rel = $_ -split '  ', 2
    $actual = (Get-FileHash -Algorithm SHA256 -LiteralPath $rel).Hash.ToLowerInvariant()
    if ($actual -ne $expected) {{ throw "Checksum mismatch: $rel" }}
}}
Write-Host "All voting bundle checksums verified."
```

## 2. Prepare Private Isolated Server Profile

Always pass an explicit trusted Framework 1.0.0 CLI executable path (never bare `forma.exe` from global `PATH`):

```powershell
powershell -ExecutionPolicy Bypass -File scripts\\voting-server-setup.ps1 -Action setup -ProfileDir C:\\FormaTest\\voting -Cli C:\\FormaKit\\forma.exe
```

Optional: grant `voting.admin` to a specific test operator UUID (updates `operator\\access.json` and re-seals `server.toml` atomically):
```powershell
powershell -ExecutionPolicy Bypass -File scripts\\voting-server-setup.ps1 -Action grant-admin -ProfileDir C:\\FormaTest\\voting -AdminPlayerId 00000000-0000-4000-8000-000000000001 -Cli C:\\FormaKit\\forma.exe
```

## 3. Start Dedicated Server & Inspect via CLI

Run from inside `C:\\FormaTest\\voting` (so the trusted CLI discovers `server.toml` directly; `--profile` selects a registered profile name rather than a path):
```powershell
cd C:\\FormaTest\\voting
C:\\FormaKit\\forma.exe --offline server validate --json
C:\\FormaKit\\forma.exe --offline server install --artifact <path-to-server-artifact-dir> --public-key <base64-pubkey> --manifest-sha256 <sha256>
C:\\FormaKit\\forma.exe server start
```

In a second terminal inside `C:\\FormaTest\\voting`:
```powershell
cd C:\\FormaTest\\voting
C:\\FormaKit\\forma.exe server status --json
C:\\FormaKit\\forma.exe server resources list --json
C:\\FormaKit\\forma.exe server players --json
```

## 4. Run Two-Player Scenario (11 Deterministic Steps & Expected Transcript)

Launch two packaged Forma clients with separate `-FormaSaved` folders and `-FormaExperience=C:\\FormaTest\\voting\\experience`, join `127.0.0.1:7777`, and compare against `expected-messages.json`:

| Step | Actor | Command / Action | Expected Visible Output |
| --- | --- | --- | --- |
| 1 | Player A | Connect | `Voting client synchronized: Round 1 (open) \\| What should the next activity be? \\| 1) Street racing: 0, 2) Exploration: 0, 3) Free roam: 0 \\| Total: 0` |
| 2 | Player B | Connect | `Voting client synchronized: Round 1 (open) \\| What should the next activity be? \\| 1) Street racing: 0, 2) Exploration: 0, 3) Free roam: 0 \\| Total: 0` |
| 3 | Player A | `/vote 1` | `Vote accepted for option 1 (Round 1 total: 1 \\| 1:1, 2:0, 3:0)` |
| 4 | Player B | `/vote 2` | `Vote accepted for option 2 (Round 1 total: 2 \\| 1:1, 2:1, 3:0)` |
| 5 | Both | `/vote results` | `Round 1 (open) \\| What should the next activity be? \\| 1) Street racing: 1, 2) Exploration: 1, 3) Free roam: 0 \\| Total: 2 (rev <N>)` |
| 6 | Player A | `/vote 3` | `Vote action rejected (conflict): You have already voted in round 1` (totals remain `Total: 2`) |
| 7 | Player B | Disconnect | Peer disconnected; Player B's vote remains in `server:voting.private` |
| 8 | Player B | Reconnect | Receives current Round 1 baseline (`Total: 2`) via `State.SubscribeScoped` |
| 9 | Both | `/vote results` (+ Player B `/vote 3`) | Both show `Total: 2`; Player B duplicate `/vote 3` -> `Vote action rejected (conflict): You have already voted in round 1` |
| 10 | Ordinary / Operator | `/vote reset` | Ordinary player -> `Vote action denied: Missing permission: voting.admin`; authorized operator (`voting.admin`) -> `Round reset accepted: now on round 2 (open)` |
| 11 | Both | `/vote results` | `Round 2 (open) \\| What should the next activity be? \\| 1) Street racing: 0, 2) Exploration: 0, 3) Free roam: 0 \\| Total: 0 (rev <N>)` |

## 5. Stop & Cleanup

```powershell
cd C:\\FormaTest\\voting
C:\\FormaKit\\forma.exe server stop
cd C:\\Work\\{ARTIFACT_NAME}
powershell -ExecutionPolicy Bypass -File scripts\\voting-server-setup.ps1 -Action cleanup -ProfileDir C:\\FormaTest\\voting -RemoveProfileDir
```
"""


def cmd_seal(args: argparse.Namespace) -> None:
    profile = Path(args.profile).resolve()
    digest = seal_server_toml(profile)
    print(json.dumps({"profile": str(profile), "serverTomlSha256": digest}, indent=2))


def cmd_package(args: argparse.Namespace) -> None:
    src = find_voting_source()
    cli_path = resolve_cli(args.cli)
    out_dir = Path(args.output).resolve()
    if out_dir.exists():
        if not args.overwrite:
            raise SystemExit(f"Output directory already exists: {out_dir} (pass --overwrite)")
        shutil.rmtree(out_dir)
    out_dir.mkdir(parents=True)

    profile_out = out_dir / "voting"
    copy_voting_profile(src, profile_out)

    with tempfile.TemporaryDirectory(prefix="forma-voting-pkg-") as tmp:
        tmp_root = Path(tmp).resolve()
        env = {"FORMA_DATA_DIR": str(tmp_root / "data")}

        # Build deterministic split archives
        pkg_stage = tmp_root / "voting"
        shutil.copytree(profile_out / "experience" / "packages" / "voting", pkg_stage)
        run_cli(cli_path, pkg_stage, "validate", env_override=env)
        run_cli(cli_path, pkg_stage, "build", "--split", env_override=env)
        first = {p.name: p.read_bytes() for p in sorted((pkg_stage / "dist").glob("*.forma"))}
        for name in first:
            run_cli(cli_path, pkg_stage, "inspect", str(pkg_stage / "dist" / name), env_override=env)
        shutil.rmtree(pkg_stage / "dist")
        run_cli(cli_path, pkg_stage, "build", "--split", env_override=env)
        second = {p.name: p.read_bytes() for p in sorted((pkg_stage / "dist").glob("*.forma"))}
        if first != second:
            raise RuntimeError("Non-deterministic split archive build for demo.voting")

        archives_dir = out_dir / "archives"
        archives_dir.mkdir()
        for name, data in sorted(first.items()):
            (archives_dir / name).write_bytes(data)
        split_report = verify_split_archives(archives_dir)

        # Install experience offline & verify frozen lock
        exp_dir = profile_out / "experience"
        run_cli(cli_path, exp_dir, "install", env_override=env)
        lock_bytes = (exp_dir / "forma.lock").read_bytes()
        if str(out_dir).encode() in lock_bytes or out_dir.as_posix().encode() in lock_bytes:
            raise RuntimeError("forma.lock leaked absolute host path")
        run_cli(cli_path, exp_dir, "install", "--frozen", env_override=env)
        chk = json.loads(run_cli(cli_path, exp_dir, "check", "--json", env_override=env).stdout)
        if not chk.get("ok"):
            raise RuntimeError(f"Packaged voting experience failed check: {chk}")
        shutil.rmtree(exp_dir / ".forma", ignore_errors=True)
        seal_server_toml(profile_out)

    repo_root = find_repo_root()
    scripts_out = out_dir / "scripts"
    scripts_out.mkdir()
    shutil.copyfile(Path(__file__).resolve(), scripts_out / "voting_fixture.py")
    shutil.copyfile(Path(__file__).resolve().with_name("tooling.py"), scripts_out / "tooling.py")
    ps1 = repo_root / "scripts" / "voting-server-setup.ps1"
    if ps1.is_file():
        shutil.copyfile(ps1, scripts_out / "voting-server-setup.ps1")
    shutil.copyfile(src / "expected-messages.json", out_dir / "expected-messages.json")
    lua_test = repo_root / "tests" / "voting_behavior.lua"
    if lua_test.is_file():
        (out_dir / "tests").mkdir()
        shutil.copyfile(lua_test, out_dir / "tests" / "voting_behavior.lua")

    provenance = {
        "schema": 1,
        "artifact": ARTIFACT_NAME,
        "official_pack": False,
        "release_authorized": False,
        "resource_id": "demo.voting",
        "server_only_marker": SERVER_ONLY_MARKER,
        "reviewed_revisions": {
            "cli": CLI_COMMIT,
            "sdk": SDK_COMMIT,
            "sdk_distribution": SDK_DISTRIBUTION_COMMIT,
            "sdk_fingerprint": SDK_FINGERPRINT,
            "forma": FORMA_COMMIT,
        },
        "lock_sha256": sha256_bytes(lock_bytes),
        "archives": {
            "archives/demo.voting-1.0.0.forma": split_report["demo.voting-1.0.0.forma"],
            "archives/demo.voting-1.0.0-client.forma": split_report["demo.voting-1.0.0-client.forma"],
            "archives/demo.voting-1.0.0-server.forma": split_report["demo.voting-1.0.0-server.forma"],
        },
    }
    write_lf(out_dir / "provenance.json", json.dumps(provenance, indent=2) + "\n")
    write_lf(out_dir / "WINDOWS_RUNBOOK.md", render_windows_runbook())

    # Sort purely by POSIX relative path so checksums.sha256 is byte-identical on macOS, Linux, and Windows.
    files = sorted(
        (p for p in out_dir.rglob("*") if p.is_file() and p.name != "checksums.sha256"),
        key=lambda p: p.relative_to(out_dir).as_posix(),
    )
    checksum_lines = [f"{sha256_file(p)}  {p.relative_to(out_dir).as_posix()}" for p in files]
    write_lf(out_dir / "checksums.sha256", "\n".join(checksum_lines) + "\n")

    summary = {
        "output": str(out_dir),
        "lockSha256": sha256_bytes(lock_bytes),
        "split": split_report,
        "checksumsSha256": sha256_file(out_dir / "checksums.sha256"),
        "fileCount": len(checksum_lines),
    }
    if args.zip:
        zip_path = Path(args.zip).resolve()
        zip_path.parent.mkdir(parents=True, exist_ok=True)
        all_files = sorted(
            (p for p in out_dir.rglob("*") if p.is_file()),
            key=lambda p: p.relative_to(out_dir).as_posix(),
        )
        with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            for file_path in all_files:
                rel = f"{ARTIFACT_NAME}/{file_path.relative_to(out_dir).as_posix()}"
                zi = zipfile.ZipInfo(rel, date_time=(1980, 1, 1, 0, 0, 0))
                zi.compress_type = zipfile.ZIP_DEFLATED
                zi.external_attr = 0o100644 << 16
                zf.writestr(zi, file_path.read_bytes())
        summary["zip"] = str(zip_path)
        summary["zipSha256"] = sha256_file(zip_path)
    print(json.dumps(summary, indent=2))


def cmd_verify_all(args: argparse.Namespace) -> None:
    src = find_voting_source()
    cli_path = resolve_cli(args.cli)
    sdk_dir = Path(args.sdk).resolve() if args.sdk else None

    audit = static_contract_audit(src, sdk_dir=sdk_dir)

    with tempfile.TemporaryDirectory(prefix="forma-voting-verify-") as tmp:
        tmp_root = Path(tmp).resolve()
        env = {"FORMA_DATA_DIR": str(tmp_root / "data")}

        sdk_linked = False
        if sdk_dir:
            run_cli(cli_path, tmp_root, "sdk", "install", "--path", str(sdk_dir), env_override=env)
            sdk_linked = True

        # 1. Validate, link, check, and split-build demo.voting deterministically
        pkg_dir = tmp_root / "pkg"
        shutil.copytree(src / "experience" / "packages" / "voting", pkg_dir)
        run_cli(cli_path, pkg_dir, "validate", env_override=env)
        if sdk_linked:
            run_cli(cli_path, pkg_dir, "sdk", "link", env_override=env)
        pkg_check = json.loads(run_cli(cli_path, pkg_dir, "check", "--json", env_override=env).stdout)
        if not pkg_check.get("ok"):
            raise RuntimeError(f"demo.voting check failed: {pkg_check}")
        api_warns = [c for c in pkg_check["checks"] if c["check"] == "api" and c["status"] != "pass"]
        if api_warns:
            raise RuntimeError(f"demo.voting reported unknown SDK API warnings: {api_warns}")

        run_cli(cli_path, pkg_dir, "build", "--split", env_override=env)
        first = {p.name: p.read_bytes() for p in sorted((pkg_dir / "dist").glob("*.forma"))}
        assert len(first) == 3, "Expected full, client, and server archives"
        for name in first:
            run_cli(cli_path, pkg_dir, "inspect", str(pkg_dir / "dist" / name), env_override=env)
        split_report = verify_split_archives(pkg_dir / "dist")

        shutil.rmtree(pkg_dir / "dist")
        run_cli(cli_path, pkg_dir, "build", "--split", env_override=env)
        second = {p.name: p.read_bytes() for p in sorted((pkg_dir / "dist").glob("*.forma"))}
        if first != second:
            raise RuntimeError("Non-deterministic split archive build for demo.voting")

        # 2. Prepare full server profile, install offline/frozen, verify relocation & CLI server validate
        prof_dir = tmp_root / "voting"
        copy_voting_profile(src, prof_dir)
        exp_dir = prof_dir / "experience"
        run_cli(cli_path, exp_dir, "install", env_override=env)
        lock_bytes = (exp_dir / "forma.lock").read_bytes()
        assert str(tmp_root).encode() not in lock_bytes and tmp_root.as_posix().encode() not in lock_bytes
        tree = run_cli(cli_path, exp_dir, "tree", env_override=env).stdout.strip()
        assert "demo.voting@1.0.0 [direct]" in tree
        run_cli(cli_path, exp_dir, "install", "--frozen", env_override=env)
        shutil.rmtree(exp_dir / ".forma", ignore_errors=True)

        # Verify source server.toml lockSha256 already matches deterministic lock
        src_server_toml = (src / "server.toml").read_text(encoding="utf-8")
        if f'lockSha256 = "{sha256_bytes(lock_bytes)}"' not in src_server_toml:
            raise RuntimeError("fixtures/voting/server.toml lockSha256 is out of date with demo.voting")

        # Verify CLI `server validate --json` on private profile (plus idempotent re-application,
        # readability of server.toml + nested operator config, atomic replacement, and spaces in path).
        enforce_private_permissions(prof_dir)
        enforce_private_permissions(prof_dir)
        verify_windows_profile_permissions(prof_dir)
        assert (prof_dir / "server.toml").read_text(encoding="utf-8").startswith("schema = 1")
        assert json.loads((prof_dir / "operator" / "config" / "demo.voting" / "server.json").read_text(encoding="utf-8"))["version"] == 1
        # Exercise atomic replacement + reseal + ACL re-enforcement on server.toml.
        write_lf(prof_dir / "server.toml", (prof_dir / "server.toml").read_text(encoding="utf-8"))
        seal_server_toml(prof_dir)
        enforce_private_permissions(prof_dir)
        verify_windows_profile_permissions(prof_dir)

        try:
            srv_val = json.loads(run_cli(cli_path, prof_dir, "server", "validate", "--json", env_override=env).stdout)
        except Exception as exc:
            if os.name == "nt":
                ident, sid = current_windows_identity()
                diag = [
                    inspect_windows_acl(prof_dir, expected_sid=sid, current_identity=ident),
                    inspect_windows_acl(prof_dir / "server.toml", expected_sid=sid, current_identity=ident),
                ]
                raise RuntimeError(f"{exc}\nWindows ACL diagnostics:\n{json.dumps(diag, indent=2)}") from exc
            raise
        if not srv_val.get("ok") or not srv_val.get("valid"):
            raise RuntimeError(f"CLI server validate failed: {srv_val}")
        assert srv_val.get("fingerprint") == SDK_FINGERPRINT
        assert srv_val.get("order") == ["demo.voting"]

        # Verify copied profiles inside paths containing spaces and Unicode validate cleanly.
        for label in ("Voting Profile With Spaces", "Voting Caf\u00e9 Space"):
            spaced_prof = tmp_root / label / "voting"
            shutil.copytree(prof_dir, spaced_prof)
            enforce_private_permissions(spaced_prof)
            verify_windows_profile_permissions(spaced_prof)
            spaced_val = json.loads(run_cli(cli_path, spaced_prof, "server", "validate", "--json", env_override=env).stdout)
            if not spaced_val.get("ok") or not spaced_val.get("valid"):
                raise RuntimeError(f"Profile CLI server validate failed for {label!r}: {spaced_val}")

        # 3. Relocated experience passes install --frozen
        reloc_exp = tmp_root / "Relocated Voting Experience"
        shutil.copytree(exp_dir, reloc_exp)
        run_cli(cli_path, reloc_exp, "install", "--frozen", env_override=env)
        assert (reloc_exp / "forma.lock").read_bytes() == lock_bytes

        # 4. Negative checks: tampered operator/network.json digest, invalid sealed network route,
        #    tampered installed script checksum, and missing dependency.
        #    Each negative profile uses the valid leaf directory name `voting` and owner-only ACLs so
        #    rejection is proven to come from the exact intended validation rule rather than an
        #    unrelated elevation, ACL, or directory-name error.
        bad_net_prof = tmp_root / "neg-tampered-net" / "voting"
        shutil.copytree(prof_dir, bad_net_prof)
        write_lf(bad_net_prof / "operator" / "network.json", '{"schema":1,"routes":{}}\n')
        enforce_private_permissions(bad_net_prof)
        verify_windows_profile_permissions(bad_net_prof)
        bad_net_res = run_cli(cli_path, bad_net_prof, "server", "validate", "--json", env_override=env, expect_ok=False)
        assert_server_validate_rejection(
            bad_net_res.stdout,
            expected_code="invalid_profile",
            required_substrings=("operator/network.json", "digest"),
            forbidden_substrings=("without elevation", "restrict profile folder", "operator acl", "operator sid", "access is denied", "os error 5"),
            label="tampered operator/network.json digest check",
        )

        bad_route_prof = tmp_root / "neg-invalid-route" / "voting"
        shutil.copytree(prof_dir, bad_route_prof)
        bad_route_doc = json.loads((bad_route_prof / "operator" / "network.json").read_text(encoding="utf-8"))
        bad_route_doc["routes"]["demo.voting"]["toServer"]["vote.cast"]["fields"]["sender"] = "string"
        write_lf(bad_route_prof / "operator" / "network.json", json.dumps(bad_route_doc, indent=2) + "\n")
        seal_server_toml(bad_route_prof)
        enforce_private_permissions(bad_route_prof)
        verify_windows_profile_permissions(bad_route_prof)
        bad_route_res = run_cli(cli_path, bad_route_prof, "server", "validate", "--json", env_override=env, expect_ok=False)
        assert_server_validate_rejection(
            bad_route_res.stdout,
            expected_code="invalid_profile",
            required_substrings=("operator/network.json", "vote.cast"),
            forbidden_substrings=("without elevation", "restrict profile folder", "operator acl", "operator sid", "digest", "access is denied", "os error 5"),
            label="invalid sealed operator/network.json route check",
        )

        tamper_exp = tmp_root / "tamper-exp"
        shutil.copytree(exp_dir, tamper_exp)
        write_lf(tamper_exp / "resources" / "demo.voting" / "server" / "main.lua", "-- tampered\n")
        run_cli(cli_path, tamper_exp, "install", "--frozen", env_override=env, expect_ok=False)
        tamper_chk = json.loads(run_cli(cli_path, tamper_exp, "check", "--json", env_override=env, expect_ok=False).stdout)
        if tamper_chk.get("ok") is not False:
            raise RuntimeError(f"Expected tampered resource check to fail: {tamper_chk}")

        missing_dep_exp = tmp_root / "missing-dep"
        shutil.copytree(src / "experience", missing_dep_exp)
        bad_pkg_toml = missing_dep_exp / "packages" / "voting" / "package.toml"
        write_lf(
            bad_pkg_toml,
            bad_pkg_toml.read_text(encoding="utf-8") + '"demo.missing" = "^1.0.0"\n',
        )
        missing_dep_res = run_cli(cli_path, missing_dep_exp, "install", env_override=env, expect_ok=False)
        combined_dep_err = (missing_dep_res.stdout + "\n" + missing_dep_res.stderr).lower()
        if "demo.missing" not in combined_dep_err:
            raise RuntimeError(f"Expected missing dependency error to reference demo.missing: {combined_dep_err}")

        # 5. Syntax-check tests/voting_behavior.lua via CLI built-in Lua 5.4 parser
        lua_test = find_repo_root() / "tests" / "voting_behavior.lua"
        lua_test_syntax = False
        if lua_test.is_file():
            syn_pkg = tmp_root / "syn-test"
            (syn_pkg / "client").mkdir(parents=True)
            shutil.copyfile(lua_test, syn_pkg / "client" / "main.lua")
            write_lf(
                syn_pkg / "package.toml",
                'schema = 1\n[package]\nid = "demo.voting-syntax"\nname = "Syntax"\ntype = "resource"\nversion = "1.0.0"\nruntime = "^1.0.0"\ncapabilities = ["log"]\n[scripts]\nclient = ["client/main.lua"]\n[dependencies]\n',
            )
            syn = json.loads(run_cli(cli_path, syn_pkg, "check", "--json", env_override=env).stdout)
            if not syn.get("ok"):
                raise RuntimeError(f"tests/voting_behavior.lua failed Lua 5.4 syntax check: {syn}")
            lua_test_syntax = True

    print(json.dumps({
        "ok": True,
        "sdkVersion": SDK_VERSION,
        "sdkCommit": SDK_COMMIT,
        "sdkDistributionCommit": SDK_DISTRIBUTION_COMMIT,
        "sdkFingerprint": SDK_FINGERPRINT,
        "cliCommit": CLI_COMMIT,
        "formaCommit": FORMA_COMMIT,
        "sdkLinkedCheck": sdk_linked,
        "luaTestSyntaxChecked": lua_test_syntax,
        "serverValidatePassed": True,
        "negativeChecksPassed": {
            "tamperedOperatorNetworkRejected": True,
            "invalidNetworkRouteRejected": True,
            "tamperedResourceChecksumRejected": True,
            "missingDependencyRejected": True,
        },
        "lockSha256": sha256_bytes(lock_bytes),
        "splitArchives": split_report,
        "contractAudit": audit,
    }, indent=2))


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(description="08P multiplayer voting fixture verifier and bundler")
    sub = p.add_subparsers(dest="command", required=True)

    va = sub.add_parser("verify-all", help="Run full offline verification of demo.voting, split archives, and server profile")
    va.add_argument("--cli", default=None)
    va.add_argument("--sdk")
    va.set_defaults(func=cmd_verify_all)

    sl = sub.add_parser("seal", help="Recompute lock and operator SHA-256 digests in server.toml")
    sl.add_argument("--profile", required=True)
    sl.set_defaults(func=cmd_seal)

    pk = sub.add_parser("package", help="Build portable Windows voting distribution folder (and optional zip)")
    pk.add_argument("--cli", default=None)
    pk.add_argument("--output", required=True)
    pk.add_argument("--zip")
    pk.add_argument("--overwrite", action="store_true")
    pk.set_defaults(func=cmd_package)

    return p


if __name__ == "__main__":
    parser = build_parser()
    parsed = parser.parse_args()
    parsed.func(parsed)

"""Produce self-contained resource manager inputs without executing Lua."""
import argparse
import json
from pathlib import Path
import shutil
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from tooling import resolve_trusted_cli

ROOT = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser()
parser.add_argument("--cli", default=None, help="Explicit path to a trusted Framework 1.0.0 forma CLI binary")
parser.add_argument("--output", type=Path, default=ROOT / "fixtures/generated")
parser.add_argument("--check", action="store_true", help="Also exercise the new CLI and Lua 5.4")
args = parser.parse_args()
cli = resolve_trusted_cli(args.cli, root_dir=ROOT)
out = args.output.resolve()
if args.check:
    probe = json.loads(subprocess.check_output(
        [cli, "--offline", "doctor", "--json"], cwd=ROOT, encoding="utf8"))
    if not any(c["check"] == "lua" and c["status"] == "pass" for c in probe["checks"]):
        raise SystemExit("--check requires a Lua 5.4 compiler. Set FORMA_LUAC.")
out.mkdir(parents=True, exist_ok=False)
results = {}

def run(folder, *cmd, success=True):
    p = subprocess.run([cli, "--offline", *cmd], cwd=folder, capture_output=True, text=True)
    if p.returncode != (0 if success else 1):
        raise RuntimeError(f"{folder.name} {cmd}: {p.stdout} {p.stderr}")
    return p.stdout

def write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(text.encode())

def record(folder, command="install --frozen", accepted=True, native="accept", runtime="eligible"):
    run(folder, *command.split(), success=accepted)
    check = accepted and folder.name != "lua-syntax"
    if args.check:
        result = json.loads(run(folder, "check", "--json", success=check))
        if result["ok"] != check:
            raise RuntimeError(f"Unexpected check result in {folder.name}")
    results[folder.name] = dict(command=command, accepted=accepted, check_with_lua54=check,
                                native_discovery=native, runtime=runtime)
    shutil.rmtree(folder / ".forma", ignore_errors=True)

def create(name, packages=(), roots=(), scripts=None, metadata="", install=True):
    folder = out / name
    folder.mkdir()
    for package in packages:
        source = "bundles" if package == "examples" else "resources"
        # Copy only the known example inputs, never a developer's local files.
        src = ROOT / source / package
        for name in ("package.toml", "README.md", "client/main.lua", "shared/setup.lua"):
            item = src / name
            if item.is_file():
                if item.is_symlink() or src.resolve() not in item.resolve().parents:
                    raise ValueError(f"Unsafe example input {item}")
                target = folder / "sources" / package / name
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(item, target)
    if scripts is not None or metadata:
        pkg = folder / "sources/hello"
        manifest = pkg / "package.toml"
        text = manifest.read_text().replace("[scripts]", metadata + "\n[scripts]")
        if scripts is not None:
            text = text.split("[scripts]")[0] + "[scripts]\n"
            for role, paths in scripts.items():
                text += role + " = " + json.dumps(paths) + "\n"
                for path in paths:
                    write(pkg / path, f'Forma.Log.Info("{path}")\n')
        write(manifest, text)
    deps = "".join(f'"forma.{key}" = "^1"\n' for key in roots)
    paths = "".join(f'"forma.{key}" = "sources/{key}"\n' for key in packages)
    write(folder / "experience.toml", f"schema = 1\n[dependencies]\n{deps}\n[sources]\n{paths}")
    if install:
        run(folder, "install")
    return folder

def hello(name, **kwargs):
    return create(name, ["hello"], ["hello"], **kwargs)

record(create("empty"))
record(hello("hello"))
pair = ["hello", "example-commands"]
record(create("multiple", pair, pair))
record(create("direct", pair, pair[1:]))
all_resources = pair + ["example-dependencies"]
record(create("shared-dependency", all_resources, all_resources[1:]))
folder = create("nested-bundles", all_resources + ["examples"], ["outer"], install=False)
write(folder / "sources/outer/package.toml",
      'schema=1\n[package]\nid="forma.outer"\nname="Outer"\ntype="bundle"\nversion="1.0.0"\n[dependencies]\n"forma.examples"="^1"\n')
with (folder / "experience.toml").open("ab") as f:
    f.write(b'"forma.outer" = "sources/outer"\n')
run(folder, "install")
record(folder)
record(hello("order", scripts={"shared": ["shared/z.lua","shared/a.lua"],
                               "client": ["client/main.lua","client/b.lua"],
                               "server": ["server/private.lua"]}),
       runtime="shared/z, shared/a, client/main, client/b. Never server/private")
record(hello("runtime", metadata='runtime = "^0.1"'), runtime="requires runtime 0.1.x")
record(hello("capabilities", metadata='capabilities = ["log","commands","resources"]'),
       runtime="declarations confer no grants")
record(hello("client-only", scripts={"client": ["client/main.lua"]}))
record(hello("shared-client", scripts={"shared":["shared/a.lua"],"client":["client/main.lua"]}))
folder = hello("update")
run(folder / "sources/hello", "version", "patch")
run(folder, "add", "sources/hello")
if "forma.hello@1.0.1" not in run(folder, "tree"):
    raise RuntimeError("Updated package version not installed")
record(folder)

for name, old, new in [
    ("broken-toml", "[package]", "[package"),
    ("incorrect-id", "forma.hello", "forma.other"),
    ("invalid-version", "1.0.0", "01.0.0"),
    ("invalid-dependency", "[dependencies]", '[dependencies]\n"bad.id" = "!?"'),
    ("missing-dependency", "[dependencies]", '[dependencies]\n"missing.dep" = "^1"'),
    ("missing-script", "client/main.lua", "client/lost.lua")
]:
    folder = hello(name)
    path = folder / "resources/forma.hello/package.toml"
    write(path, path.read_text().replace(old,new))
    record(folder, "validate resources/forma.hello" if name not in ("incorrect-id","missing-dependency") else "install --frozen",
           False, "reject " + name + " or integrity mismatch", "do not run")
folder = hello("modified")
write(folder / "resources/forma.hello/client/main.lua", "-- modified\n")
record(folder, "install --frozen", False, "reject integrity mismatch", "do not run")
folder = hello("checksum")
lock = folder / "forma.lock"
write(lock, lock.read_text().replace('checksum = "', 'checksum = "x'))
record(folder, "tree", False, "reject invalid checksum", "do not run")
for name, meta in [("runtime-incompatible", 'runtime = ">=900.0.0"'),
                   ("capability-unknown", 'capabilities = ["future.unsupported"]')]:
    record(hello(name, metadata=meta), runtime="runtime policy pending. No grant or automatic execution")
folder = hello("lua-syntax", install=False)
write(folder / "sources/hello/client/main.lua", "local =\n")
run(folder, "install")
record(folder, runtime="compile error. Never execute")
write(out / "expected.json", json.dumps(results, indent=2, sort_keys=True) + "\n")
print(len(results), "portable cases written to", out)

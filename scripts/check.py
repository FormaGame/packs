"""Offline acceptance against a real CLI in a fresh workspace."""
import argparse
import hashlib
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from tooling import resolve_trusted_cli

parser = argparse.ArgumentParser()
parser.add_argument("--cli", default=None, help="Explicit path to a trusted Framework 1.0.0 forma CLI binary")
args = parser.parse_args()
root = Path(__file__).resolve().parents[1]
cli = Path(resolve_trusted_cli(args.cli, root_dir=root))

def run(folder, *args):
    return subprocess.check_output([str(cli), "--offline", *args], cwd=folder, text=True)

with tempfile.TemporaryDirectory() as d:
    work = Path(d) / "Portable Projects"
    for category in ("resources", "bundles"):
        shutil.copytree(root / category, work / category,
                        ignore=shutil.ignore_patterns("dist", ".forma", ".DS_Store"))
        for pkg in sorted((work / category).iterdir()):
            if not pkg.is_dir():
                continue
            run(pkg, "validate")
            run(pkg, "build")
            archive, = (pkg / "dist").glob("*.forma")
            data = archive.read_bytes()
            run(pkg, "inspect", str(archive))
            run(pkg, "build")
            assert data == archive.read_bytes()
            print(archive.name, hashlib.sha256(data).hexdigest())
    world = work / "experiences/playground"
    world.mkdir(parents=True)
    shutil.copyfile(root / "experiences/playground/experience.toml", world / "experience.toml")
    run(world, "install")
    lock = (world / "forma.lock").read_bytes()
    tree = run(world, "tree")
    print(tree)
    assert str(work).encode() not in lock
    assert len(tree.splitlines()) == 4 and "forma.examples@1.0.0 [direct]" in tree
    assert "forma.example-commands@1.0.0 -> forma.hello" in tree
    assert "forma.example-dependencies@1.0.0 -> forma.example-commands, forma.hello" in tree
    assert {p.name for p in (world / "resources").iterdir()} == {
        "forma.hello", "forma.example-commands", "forma.example-dependencies"}
    moved = work.rename(Path(d) / "Moved")
    world = moved / "experiences/playground"
    run(world, "install", "--frozen")
    assert run(world, "tree") == tree and (world / "forma.lock").read_bytes() == lock

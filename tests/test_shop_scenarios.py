"""Unit and regression tests for scripts/shop_scenarios.py and fixtures/shop/."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import shop_scenarios as ss


class ShopScenariosUnitTests(unittest.TestCase):
    def test_permissions_schema_validation(self):
        ss.validate_permissions_doc({"version": 1, "allow": ["demo.shop.view"], "deny": []})
        ss.validate_permissions_doc({"version": 1, "allow": [], "deny": ["demo.shop.view"]})
        for bad in (
            {"version": 2, "allow": [], "deny": []},
            {"version": True, "allow": [], "deny": []},
            {"version": 1, "allow": ["demo.shop.*"], "deny": []},
            {"version": 1, "allow": ["Demo.Shop"], "deny": []},
            {"version": 1, "allow": ["demo.shop.view", "demo.shop.view"], "deny": []},
            {"version": 1, "allow": [], "deny": [], "extra": True},
            {"version": 1, "allow": []},
        ):
            with self.assertRaises(ValueError):
                ss.validate_permissions_doc(bad)

    def test_guard_refuses_default_fixture_mutation(self):
        with self.assertRaises(SystemExit):
            ss.guard_not_repo_default(ROOT / "fixtures" / "shop")
        with self.assertRaises(SystemExit):
            ss.guard_not_repo_default(ROOT / "fixtures" / "shop" / "packages" / "catalog")

    def test_static_contract_audit_passes_default_packages(self):
        audit = ss.static_contract_audit(ROOT / "fixtures" / "shop")
        self.assertEqual(set(audit.keys()), {"hello", "catalog", "shop"})
        self.assertIn("Exports.Register", audit["catalog"]["calls"])
        self.assertIn("Exports.Call", audit["shop"]["calls"])
        self.assertIn("Permissions.Has", audit["shop"]["calls"])
        self.assertIn("Timers.SetTimeout", audit["shop"]["calls"])
        self.assertIn("Commands.Register", audit["hello"]["calls"])

    def test_static_contract_audit_rejects_non_wp01_and_undeclared_caps(self):
        with tempfile.TemporaryDirectory() as tmp:
            copy = Path(tmp) / "shop"
            ss.copy_clean_experience(ROOT / "fixtures" / "shop", copy)
            # Non-WP01 API should fail audit.
            cat = copy / "packages" / "catalog" / "client" / "main.lua"
            cat.write_text(cat.read_text(encoding="utf-8") + "\nForma.Network.Send()\n", encoding="utf-8")
            with self.assertRaises(RuntimeError):
                ss.static_contract_audit(copy)

        with tempfile.TemporaryDirectory() as tmp:
            copy = Path(tmp) / "shop"
            ss.copy_clean_experience(ROOT / "fixtures" / "shop", copy)
            # Undeclared capability should fail audit.
            manifest = copy / "packages" / "catalog" / "package.toml"
            manifest.write_text(
                manifest.read_text(encoding="utf-8").replace('"exports.register", ', ""),
                encoding="utf-8",
            )
            with self.assertRaises(RuntimeError):
                ss.static_contract_audit(copy)

    def test_default_packages_have_no_broken_inputs_or_operator_files(self):
        shop_root = ROOT / "fixtures" / "shop"
        catalog = (shop_root / "packages" / "catalog" / "client" / "main.lua").read_text(encoding="utf-8")
        self.assertIn("cap = 10,", catalog)
        self.assertNotIn("Intentional catalog startup failure", catalog)
        self.assertEqual(list(shop_root.rglob("permissions.json")), [])
        self.assertEqual(list(shop_root.rglob("security.json")), [])

    def test_expected_messages_covers_all_required_scenarios(self):
        doc = json.loads((ROOT / "fixtures" / "shop" / "expected-messages.json").read_text(encoding="utf-8"))
        self.assertEqual(doc["sdkFingerprint"], ss.SDK_FINGERPRINT)
        self.assertIs(doc["officialPack"], False)
        ids = {s["id"] for s in doc["scenarios"]}
        expected = {
            "shop.starter.hello",
            "shop.permission.denied_default",
            "shop.quote.baseline_10",
            "shop.quote.boots_25",
            "shop.quote.price_12",
            "shop.startup_failure.live_rollback",
            "shop.quote.price_14",
            "shop.rapid_edits.15_to_16",
            "shop.dependency.removed_edge",
            "shop.dependency.removed_absent",
            "shop.permission.removed",
            "shop.restart_and_teardown",
        }
        self.assertTrue(expected <= ids)

    def test_cli_subcommands_offline_mutation_and_teardown(self):
        """Regression test for locked-source refresh (dev --once --watch-only) and graph update."""
        cli_env = os.environ.get("FORMA_CLI")
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp) / "exp"
            op = Path(tmp) / "operator"
            ss.copy_clean_experience(ROOT / "fixtures" / "shop", work)

            def run_script(*script_args):
                out = subprocess.check_output(
                    [sys.executable, str(ROOT / "scripts" / "shop_scenarios.py"), *script_args],
                    text=True,
                )
                return json.loads(out)

            cli_args = ["--cli", cli_env] if cli_env else []
            g = run_script("grant-permission", "--operator-dir", str(op))
            self.assertEqual(g["document"]["allow"], ["demo.shop.view"])

            p12 = run_script("price-12", "--experience", str(work), *cli_args)
            self.assertEqual(p12["price"], 12)
            cat12 = (work / "packages" / "catalog" / "client" / "main.lua").read_text(encoding="utf-8")
            self.assertIn("cap = 12,", cat12)
            self.assertIn("boots = 25", cat12)

            sf = run_script("startup-failure", "--experience", str(work), *cli_args)
            self.assertEqual(sf["scenario"], "startup-failure")
            self.assertIn("Intentional catalog startup failure", (work / "packages" / "catalog" / "client" / "main.lua").read_text(encoding="utf-8"))

            p14 = run_script("price-14", "--experience", str(work), *cli_args)
            self.assertEqual(p14["price"], 14)
            cat14 = (work / "packages" / "catalog" / "client" / "main.lua").read_text(encoding="utf-8")
            self.assertIn("cap = 14,", cat14)
            self.assertIn("boots = 25", cat14)

            re_out = run_script("rapid-edits", "--experience", str(work), "--delay-ms", "5", *cli_args)
            self.assertEqual(re_out["expected"]["commands"], 1)
            self.assertEqual(re_out["expected"]["responses"], 1)
            self.assertEqual(re_out["expected"]["expirations"], 1)
            self.assertIn("cap = 16,", (work / "packages" / "catalog" / "client" / "main.lua").read_text(encoding="utf-8"))

            dep = run_script("remove-dependency", "--experience", str(work), "--mode", "edge", *cli_args)
            self.assertEqual(dep["expected"]["code"], "dependency_failed")

            rm_perm = run_script("remove-permission", "--operator-dir", str(op))
            self.assertEqual(rm_perm["document"]["allow"], [])

            td = run_script("teardown", "--experience", str(work), "--operator-dir", str(op), *cli_args)
            self.assertTrue(td["removedOperatorPermissions"])
            self.assertFalse((op / "permissions.json").exists())
            self.assertIn("cap = 10,", (work / "packages" / "catalog" / "client" / "main.lua").read_text(encoding="utf-8"))

    def test_package_zip_is_deterministic_across_output_dirs(self):
        """Regression test: canonical zip root keeps portable transfer zip byte-identical across output paths."""
        cli_env = os.environ.get("FORMA_CLI")
        if not cli_env:
            self.skipTest("FORMA_CLI not set")
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            a_dir, b_dir = root / "out-a", root / "out-b"
            a_zip, b_zip = root / "a.zip", root / "b.zip"
            for d, z in ((a_dir, a_zip), (b_dir, b_zip)):
                subprocess.check_call(
                    [sys.executable, str(ROOT / "scripts" / "shop_scenarios.py"),
                     "package", "--cli", cli_env, "--output", str(d), "--zip", str(z)],
                    stdout=subprocess.DEVNULL,
                )
            self.assertEqual(a_zip.read_bytes(), b_zip.read_bytes())
            for expected_rel in (
                "experience/experience.toml",
                "experience/forma.lock",
                "scripts/shop-test.ps1",
                "scripts/run_windows_scenarios.ps1",
                "scripts/shop_scenarios.py",
                "provenance.json",
                "WINDOWS_RUNBOOK.md",
                "expected-messages.json",
                "tests/shop_behavior.lua",
                "checksums.sha256",
            ):
                self.assertTrue((a_dir / expected_rel).is_file(), f"Missing {expected_rel}")
            prov = json.loads((a_dir / "provenance.json").read_text(encoding="utf-8"))
            self.assertEqual(prov["artifact"], "forma-shop-test-1.0.0")
            self.assertEqual(prov["reviewed_revisions"]["cli"], ss.CLI_COMMIT)
            self.assertEqual(prov["reviewed_revisions"]["sdk"], ss.SDK_COMMIT)
            self.assertEqual(prov["reviewed_revisions"]["forma"], ss.FORMA_COMMIT)
            self.assertIs(prov["official_pack"], False)
            self.assertIs(prov["release_authorized"], False)

    def test_ci_workflow_pins_framework_1_0_0_and_windows_artifact(self):
        wf = (ROOT / ".github" / "workflows" / "check.yml").read_text(encoding="utf-8")
        self.assertIn("f28eb78fcfc94c678314f47421b70a1e26fc9919", wf)
        self.assertIn("428e49afaa91c4aca8e7aeafe2b2f513f767ea7c", wf)
        self.assertNotIn("bc795a7", wf)
        self.assertNotIn("9a7d51006c9116cee258798aea216a5222f86106", wf)
        self.assertNotIn("8075caae4b563fe430faa8125e1c69f4ba30e1fa", wf)
        self.assertIn("ubuntu-24.04", wf)
        self.assertIn("windows-2025", wf)
        self.assertIn("name: forma-shop-test-1.0.0", wf)
        self.assertIn("name: forma-voting-test-1.0.0", wf)
        self.assertIn("name: forma-recipes-1.0.0", wf)
        self.assertIn("shop-test.ps1", wf)
        self.assertIn("voting_fixture.py", wf)
        self.assertIn("recipes.py", wf)
        self.assertIn("RUNNER_TEMP", wf)
        self.assertIn("-WorkDir", wf)
        self.assertIn("test_shop_test_ps1.ps1", wf)

    def test_powershell_script_safety_guards_and_lf(self):
        for rel in ("scripts/shop-test.ps1", "scripts/run_windows_scenarios.ps1", "tests/test_shop_test_ps1.ps1"):
            ps_bytes = (ROOT / rel).read_bytes()
            self.assertNotIn(b"\r\n", ps_bytes, f"Expected LF line endings in {rel}")
        shop_ps = (ROOT / "scripts" / "shop-test.ps1").read_text(encoding="utf-8")
        run_ps = (ROOT / "scripts" / "run_windows_scenarios.ps1").read_text(encoding="utf-8")
        test_ps = (ROOT / "tests" / "test_shop_test_ps1.ps1").read_text(encoding="utf-8")

        # Never use GetTempPath() for default Windows workspaces (resolves under LOCALAPPDATA),
        # and never assign conditional empty arrays (`= if (...) { ... } else { @() }`), which
        # enumerate to $null in PowerShell.
        self.assertNotIn("GetTempPath", shop_ps)
        self.assertNotIn("GetTempPath", run_ps)
        self.assertNotRegex(shop_ps, r"=\s*if\s*\([^\n]*else\s*\{\s*@\(\)\s*\}")
        self.assertNotRegex(run_ps, r"=\s*if\s*\([^\n]*else\s*\{\s*@\(\)\s*\}")

        # Protected profile roots, ownership markers, strict case-sensitive permission check,
        # and literal-path Unicode/spaces safety.
        self.assertIn("$env:APPDATA", shop_ps)
        self.assertIn("$env:LOCALAPPDATA", shop_ps)
        self.assertIn(".forma-shop-test-owner.json", shop_ps)
        self.assertIn("Remove-OwnedWorkspace", shop_ps)
        self.assertIn("-LiteralPath", shop_ps)
        self.assertIn("-cnotmatch", shop_ps)
        self.assertIn("[string[]]$deny = @()", shop_ps)
        self.assertIn("return $roots.ToArray()", shop_ps)
        self.assertNotIn("return ,(", shop_ps)
        self.assertIn("demo.shop.view", shop_ps)
        self.assertIn("verify-offline", shop_ps)
        self.assertIn("Resolve-TrustedFormaCli", shop_ps)
        self.assertNotIn('[string]$Cli = "forma.exe"', shop_ps)
        self.assertNotIn('[string]$Cli = "forma.exe"', run_ps)

        # Verify all required regression categories are present in tests/test_shop_test_ps1.ps1.
        for marker in (
            "GetTempPath",
            "explicit-safe-verify",
            "existing-unrelated",
            "keep-me.txt",
            "PROTECTED_ROOTS_UNIT_OK",
            ".forma-unrelated",
            "failed-fresh-setup",
            "owned-good",
            "0x00E9",
            "grant-permission",
            "revoke-permission",
            "Demo.Shop.View",
            "STRICT_PERM_OK",
            "run_windows_scenarios.ps1",
        ):
            self.assertIn(marker, test_ps)


if __name__ == "__main__":
    unittest.main()

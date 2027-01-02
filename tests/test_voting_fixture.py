"""Unit and CLI integration tests for fixtures/voting (demo.voting) and scripts/voting_fixture.py."""

import copy
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import voting_fixture as vf


class VotingFixtureTests(unittest.TestCase):
    def setUp(self):
        self.src = ROOT / "fixtures" / "voting"

    def test_static_contract_and_role_separation_pass(self):
        audit = vf.static_contract_audit(self.src)
        self.assertIn("Commands.Register", audit["clientCalls"])
        self.assertIn("Network.Request", audit["clientCalls"])
        self.assertIn("State.SubscribeScoped", audit["clientCalls"])
        self.assertIn("Network.On", audit["serverCalls"])
        self.assertIn("State.BatchSet", audit["serverCalls"])
        self.assertIn("State.CompareAndSet", audit["serverCalls"])
        self.assertIn("Permissions.Has", audit["serverCalls"])
        self.assertNotIn("state.write", audit["clientCapabilities"])
        self.assertNotIn("network.receive", audit["clientCapabilities"])
        self.assertNotIn("commands", audit["serverCapabilities"])

    def test_network_route_validation_rejects_reserved_and_non_primitive_fields(self):
        valid = json.loads((self.src / "operator" / "network.json").read_text(encoding="utf-8"))
        vf.validate_network_json(valid)

        for mutator in (
            lambda d: d["routes"]["demo.voting"]["toServer"]["vote.cast"]["fields"].__setitem__("sender", "string"),
            lambda d: d["routes"]["demo.voting"]["toServer"]["vote.cast"]["fields"].__setitem__("requestId", "string"),
            lambda d: d["routes"]["demo.voting"]["toServer"]["vote.cast"]["fields"].__setitem__("nested", "object"),
            lambda d: d["routes"]["demo.voting"]["toServer"]["vote.cast"].pop("reply"),
        ):
            bad = copy.deepcopy(valid)
            mutator(bad)
            with self.assertRaises(ValueError):
                vf.validate_network_json(bad)

    def test_access_policy_forbids_admin_for_everyone_and_invalid_uuids(self):
        valid = json.loads((self.src / "operator" / "access.json").read_text(encoding="utf-8"))
        vf.validate_access_json(valid)

        bad_admin = copy.deepcopy(valid)
        bad_admin["everyone"]["allow"].append("voting.admin")
        with self.assertRaises(ValueError):
            vf.validate_access_json(bad_admin)

        bad_uuid = copy.deepcopy(valid)
        bad_uuid["players"]["NOT-A-UUID"] = {"allow": ["voting.admin"], "deny": [], "roles": []}
        with self.assertRaises(ValueError):
            vf.validate_access_json(bad_uuid)

    def test_config_server_only_visibility(self):
        vf.validate_config_files(self.src / "operator")

    def test_expected_messages_covers_11_step_scenario_and_fingerprint(self):
        doc = json.loads((self.src / "expected-messages.json").read_text(encoding="utf-8"))
        self.assertEqual(doc["sdkFingerprint"], vf.SDK_FINGERPRINT)
        self.assertIs(doc["officialPack"], False)
        self.assertEqual(doc["resourceId"], "demo.voting")
        self.assertEqual([s["step"] for s in doc["multiplayerScenario"]], list(range(1, 12)))

    def test_powershell_setup_script_pure_ascii_lf(self):
        for rel in ("scripts/voting-server-setup.ps1", "scripts/ci_windows_standard_user.ps1"):
            b = (ROOT / rel).read_bytes()
            self.assertNotIn(b"\r\n", b, f"Expected LF line endings in {rel}")
            self.assertFalse(b.startswith(b"\xef\xbb\xbf"), f"Unexpected UTF-8 BOM in {rel}")
            b.decode("ascii")
        setup_text = (ROOT / "scripts" / "voting-server-setup.ps1").read_text(encoding="utf-8")
        self.assertIn('GetFileName($norm) -cne "voting"', setup_text)
        self.assertIn("Invoke-ServerValidate", setup_text)
        self.assertIn("Assert-PrivateProfileAcl", setup_text)
        self.assertIn("System.Security.AccessControl.DirectorySecurity", setup_text)
        self.assertIn("System.Security.AccessControl.FileSecurity", setup_text)
        self.assertIn("[System.IO.FileSystemAclExtensions]::SetAccessControl(", setup_text)
        self.assertIn("$Directory.SetAccessControl($Acl)", setup_text)
        self.assertIn("$File.SetAccessControl($Acl)", setup_text)
        self.assertIn("InheritanceFlags]::None", setup_text)
        self.assertIn("Resolve-TrustedFormaCli", setup_text)
        self.assertNotIn('[string]$Cli = "forma.exe"', setup_text)
        self.assertNotIn("Set-Acl", setup_text)
        self.assertNotIn("icacls", setup_text)
        ci_std = (ROOT / "scripts" / "ci_windows_standard_user.ps1").read_text(encoding="utf-8")
        self.assertIn("WindowsBuiltInRole]::Administrator", ci_std)
        self.assertIn("voting_fixture.py verify-all", ci_std)
        self.assertIn("unittest discover", ci_std)
        self.assertIn("voting space profile test", ci_std)
        self.assertIn("0x00E9", ci_std)
        self.assertIn("WindowsPowerShell\\v1.0\\powershell.exe", ci_std)
        wf = (ROOT / ".github" / "workflows" / "check.yml").read_text(encoding="utf-8")
        self.assertIn("New-LocalUser", wf)
        self.assertIn("S-1-5-32-545", wf)
        self.assertIn("ci_windows_standard_user.ps1", wf)

    def test_server_validate_rejection_helper_blocks_unrelated_errors(self):
        # Genuine digest mismatch passes.
        vf.assert_server_validate_rejection(
            json.dumps({
                "ok": False,
                "code": "invalid_profile",
                "error": "invalid_profile: operator/network.json size or digest conflict",
            }),
            expected_code="invalid_profile",
            required_substrings=("operator/network.json", "digest"),
        )
        # Elevation error MUST NOT satisfy a negative profile test.
        with self.assertRaises(RuntimeError):
            vf.assert_server_validate_rejection(
                json.dumps({
                    "ok": False,
                    "code": "server_error",
                    "error": "run forma dev without elevation",
                }),
                expected_code="invalid_profile",
                required_substrings=("operator/network.json", "digest"),
            )
        # ACL or Access Denied error MUST NOT satisfy a negative profile test.
        for bad_err in (
            "invalid_profile: restrict profile folder to its operator",
            "invalid_profile: protect server.toml: Access is denied. (os error 5)",
        ):
            with self.assertRaises(RuntimeError):
                vf.assert_server_validate_rejection(
                    json.dumps({
                        "ok": False,
                        "code": "invalid_profile",
                        "error": bad_err,
                    }),
                    expected_code="invalid_profile",
                    required_substrings=("operator/network.json", "digest"),
                    forbidden_substrings=("without elevation", "restrict profile folder", "access is denied", "os error 5"),
                )

    def test_enforce_private_permissions_windows_applies_distinct_dir_and_file_sddls(self):
        sid = "S-1-5-21-1-2-3-1001"
        self.assertEqual(vf.build_windows_private_sddl(sid, is_dir=True), f"D:P(A;OICI;FA;;;{sid})")
        self.assertEqual(vf.build_windows_private_sddl(sid, is_dir=False), f"D:P(A;;FA;;;{sid})")

        with tempfile.TemporaryDirectory() as tmp:
            prof = Path(tmp) / "Voting With Spaces" / "voting"
            (prof / "operator" / "config").mkdir(parents=True)
            (prof / "server.toml").write_text("schema = 1\n", encoding="utf-8")
            (prof / "operator" / "network.json").write_text("{}\n", encoding="utf-8")
            (prof / "operator" / "config" / "server.json").write_text("{}\n", encoding="utf-8")

            applied = []
            cleared = []
            with (
                mock.patch.object(vf.os, "name", "nt"),
                mock.patch.object(vf, "current_windows_sid", return_value=sid),
                mock.patch.object(vf, "_apply_windows_private_acl", side_effect=lambda p, s: applied.append((p, s))),
                mock.patch.object(vf, "_clear_windows_readonly_attr", side_effect=lambda p: cleared.append(p)),
            ):
                vf.enforce_private_permissions(prof)

            dir_calls = [(p, s) for p, s in applied if s == f"D:P(A;OICI;FA;;;{sid})"]
            file_calls = [(p, s) for p, s in applied if s == f"D:P(A;;FA;;;{sid})"]
            self.assertEqual(len(dir_calls), 3)
            self.assertEqual(len(file_calls), 3)
            self.assertEqual(len(cleared), 3)
            # All directories must be secured top-down before any regular file.
            self.assertEqual(applied[:3], dir_calls)
            self.assertEqual(dir_calls[0][0], prof)
            self.assertTrue(all(p.is_file() for p, _ in file_calls))
            self.assertFalse(any("OICI" in s for _, s in file_calls))

    def test_evaluate_windows_acl_diagnostics_detects_empty_dacl_and_bad_file_flags(self):
        sid = "S-1-5-21-1-2-3-1001"
        valid_dir = {
            "path": "C:\\Test\\voting",
            "isDir": True,
            "currentProcessIdentity": "HOST\\forma",
            "currentOperatorSid": sid,
            "ownerSid": sid,
            "ownerMatchesOperator": True,
            "fileAttributes": ["DIRECTORY"],
            "canOpenForRead": True,
            "canInspectSecurityDescriptor": True,
            "aclInheritanceProtected": True,
            "aces": [{
                "type": "ALLOW",
                "sid": sid,
                "mask": "0x1f01ff",
                "flags": ["OBJECT_INHERIT", "CONTAINER_INHERIT"],
                "isInherited": False,
            }],
        }
        valid_file = {
            "path": "C:\\Test\\voting\\server.toml",
            "isDir": False,
            "currentProcessIdentity": "HOST\\forma",
            "currentOperatorSid": sid,
            "ownerSid": sid,
            "ownerMatchesOperator": True,
            "fileAttributes": ["ARCHIVE"],
            "canOpenForRead": True,
            "canInspectSecurityDescriptor": True,
            "aclInheritanceProtected": True,
            "aces": [{
                "type": "ALLOW",
                "sid": sid,
                "mask": "0x1f01ff",
                "flags": [],
                "isInherited": False,
            }],
        }
        self.assertEqual(vf.evaluate_windows_acl_diagnostics(valid_dir), [])
        self.assertEqual(vf.evaluate_windows_acl_diagnostics(valid_file), [])

        # Empty protected DACL on server.toml (the icacls /T failure mode) must be flagged.
        empty_file = copy.deepcopy(valid_file)
        empty_file["aces"] = []
        empty_file["canOpenForRead"] = False
        empty_file["readError"] = "winerror=5: Access is denied"
        errs = vf.evaluate_windows_acl_diagnostics(empty_file)
        self.assertTrue(any("cannot open for read" in e for e in errs))
        self.assertTrue(any("zero ACEs" in e for e in errs))

        # Directory-only inheritance flags on a regular file must be flagged.
        bad_flags_file = copy.deepcopy(valid_file)
        bad_flags_file["aces"][0]["flags"] = ["OBJECT_INHERIT", "CONTAINER_INHERIT"]
        self.assertTrue(any("directory-only inheritance flags" in e for e in vf.evaluate_windows_acl_diagnostics(bad_flags_file)))

        # Unrelated account SID (e.g. Everyone S-1-1-0 or Users S-1-5-32-545) must be flagged.
        foreign_sid = copy.deepcopy(valid_file)
        foreign_sid["aces"].append({
            "type": "ALLOW",
            "sid": "S-1-5-32-545",
            "mask": "0x1f01ff",
            "flags": [],
            "isInherited": False,
        })
        self.assertTrue(any("non-operator SID" in e for e in vf.evaluate_windows_acl_diagnostics(foreign_sid)))

    def test_cli_verify_all_and_deterministic_package(self):
        cli_env = os.environ.get("FORMA_CLI")
        if not cli_env:
            self.skipTest("FORMA_CLI not set")
        out = subprocess.check_output(
            [sys.executable, str(ROOT / "scripts" / "voting_fixture.py"), "verify-all", "--cli", cli_env],
            text=True,
        )
        res = json.loads(out)
        self.assertTrue(res["ok"])
        self.assertTrue(res["serverValidatePassed"])
        self.assertTrue(res["luaTestSyntaxChecked"])
        self.assertTrue(res["splitArchives"]["serverMarkerExcludedFromClient"])
        self.assertTrue(res["negativeChecksPassed"]["tamperedOperatorNetworkRejected"])
        self.assertTrue(res["negativeChecksPassed"]["invalidNetworkRouteRejected"])
        self.assertTrue(all(res["negativeChecksPassed"].values()))

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            a_dir, b_dir = root / "a", root / "b"
            a_zip, b_zip = root / "a.zip", root / "b.zip"
            for d, z in ((a_dir, a_zip), (b_dir, b_zip)):
                subprocess.check_call(
                    [
                        sys.executable,
                        str(ROOT / "scripts" / "voting_fixture.py"),
                        "package",
                        "--cli",
                        cli_env,
                        "--output",
                        str(d),
                        "--zip",
                        str(z),
                    ],
                    stdout=subprocess.DEVNULL,
                )
            self.assertEqual(a_zip.read_bytes(), b_zip.read_bytes())
            self.assertEqual((a_dir / "checksums.sha256").read_bytes(), (b_dir / "checksums.sha256").read_bytes())
            self.assertTrue((a_dir / "voting" / "server.toml").is_file())
            self.assertFalse((a_dir / "profile").exists())


if __name__ == "__main__":
    unittest.main()

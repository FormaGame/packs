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
        self.assertIn("*${sid}:(OI)(CI)F", setup_text)
        ci_std = (ROOT / "scripts" / "ci_windows_standard_user.ps1").read_text(encoding="utf-8")
        self.assertIn("WindowsBuiltInRole]::Administrator", ci_std)
        self.assertIn("voting_fixture.py verify-all", ci_std)
        self.assertIn("unittest discover", ci_std)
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
        # ACL error MUST NOT satisfy a negative profile test even if code is invalid_profile.
        with self.assertRaises(RuntimeError):
            vf.assert_server_validate_rejection(
                json.dumps({
                    "ok": False,
                    "code": "invalid_profile",
                    "error": "invalid_profile: restrict profile folder to its operator",
                }),
                expected_code="invalid_profile",
                required_substrings=("operator/network.json", "digest"),
            )

    def test_enforce_private_permissions_windows_uses_owner_sid_icacls(self):
        calls = []

        def fake_run(cmd, **kwargs):
            calls.append(cmd)
            if cmd[0] == "whoami":
                return subprocess.CompletedProcess(cmd, 0, stdout='"HOST\\formauser","S-1-5-21-1-2-3-1001"\n', stderr="")
            return subprocess.CompletedProcess(cmd, 0, stdout="processed 1 files\n", stderr="")

        fake_dir = Path("/tmp/fake-voting")
        with mock.patch.object(vf.os, "name", "nt"), mock.patch.object(vf.subprocess, "run", side_effect=fake_run):
            vf.enforce_private_permissions(fake_dir)
        self.assertEqual(len(calls), 2)
        self.assertEqual(calls[0][:2], ["whoami", "/user"])
        self.assertEqual(
            calls[1],
            ["icacls", str(fake_dir), "/inheritance:r", "/grant:r", "*S-1-5-21-1-2-3-1001:(OI)(CI)F", "/T", "/Q"],
        )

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

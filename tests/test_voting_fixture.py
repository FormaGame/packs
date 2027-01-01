"""Unit and CLI integration tests for fixtures/voting (demo.voting) and scripts/voting_fixture.py."""

import copy
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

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
        b = (ROOT / "scripts" / "voting-server-setup.ps1").read_bytes()
        self.assertNotIn(b"\r\n", b)
        self.assertFalse(b.startswith(b"\xef\xbb\xbf"))
        text = b.decode("ascii")
        self.assertIn('GetFileName($norm) -cne "voting"', text)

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

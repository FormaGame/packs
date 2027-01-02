"""Unit and CLI integration tests for 09D official recipes, settings, index, and P1 trusted CLI resolution."""

import copy
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import recipes as rc
import tooling
import voting_fixture as vf


class RecipesAndToolingTests(unittest.TestCase):
    def test_p1_trusted_cli_rejects_bare_names_and_wrong_versions(self):
        # Bare PATH command names must always be refused when not co-located in root_dir.
        with tempfile.TemporaryDirectory() as tmp:
            empty_root = Path(tmp)
            for bare in ("forma", "forma.exe"):
                with self.assertRaises(SystemExit) as ctx:
                    tooling.resolve_trusted_cli(bare, root_dir=empty_root)
                self.assertIn("global PATH", str(ctx.exception))

            # Fake legacy 0.1.3 executable must be refused even when passed by explicit path.
            if os.name == "posix":
                fake = empty_root / "forma-old"
                fake.write_text("#!/bin/sh\necho 'forma 0.1.3'\n", encoding="utf-8")
                fake.chmod(fake.stat().st_mode | stat.S_IXUSR)
                with self.assertRaises(SystemExit) as ctx2:
                    tooling.resolve_trusted_cli(str(fake), root_dir=empty_root)
                self.assertIn("0.1.3", str(ctx2.exception))

                fake_ok = empty_root / "forma-1.0.0"
                fake_ok.write_text("#!/bin/sh\necho 'forma 1.0.0'\n", encoding="utf-8")
                fake_ok.chmod(fake_ok.stat().st_mode | stat.S_IXUSR)
                resolved = tooling.resolve_trusted_cli(str(fake_ok), root_dir=empty_root)
                self.assertEqual(Path(resolved), fake_ok.resolve())

    def test_official_recipes_and_index_match_09d_contract(self):
        index = rc.build_recipe_index(ROOT)
        index_disk = rc.assert_canonical_json_file(ROOT / "recipes" / "index.json")
        self.assertEqual(index, index_disk)
        self.assertEqual(index["framework"], "1.0.0")
        self.assertEqual(index["fingerprint"], tooling.SDK_FINGERPRINT)

        ids = [r["id"] for r in index["recipes"]]
        self.assertEqual(ids, ["forma.base", "forma.empty", "forma.voting"])
        # Ensure no nonfunctional future stub recipes exist.
        for forbidden in ("forma.rp", "forma.racing", "forma.survival", "forma.economy"):
            self.assertNotIn(forbidden, ids)

        for entry in index["recipes"]:
            for key in (
                "name", "description", "version", "publisher", "compatibility",
                "dependencies", "installationRequirements", "configurationFields",
                "supportedExecutionModes",
            ):
                self.assertIn(key, entry)
            self.assertEqual(entry["publisher"], "forma.official")
            self.assertEqual(entry["compatibility"]["fingerprint"], tooling.SDK_FINGERPRINT)

        voting_entry = next(r for r in index["recipes"] if r["id"] == "forma.voting")
        field_keys = {f["key"] for f in voting_entry["configurationFields"]}
        self.assertTrue({
            "voting.question",
            "voting.option1",
            "voting.option2",
            "voting.option3",
            "voting.min_votes_to_close",
            "voting.allow_tie_close",
            "voting.announce_peer_events",
            "voting.audit_tag",
        } <= field_keys)
        audit_field = next(f for f in voting_entry["configurationFields"] if f["key"] == "voting.audit_tag")
        self.assertEqual(audit_field["visibility"], "server")
        self.assertEqual(audit_field["apply"], "restart")

    def test_voting_settings_lowering_valid_and_invalid_cases(self):
        sdoc = rc.assert_canonical_json_file(ROOT / "recipes" / "forma.voting" / "settings" / "demo.voting.settings.json")
        schema_doc, lowered = rc.lower_settings(
            sdoc,
            [{
                "voting.question": "Next map?",
                "voting.min_votes_to_close": 3,
                "voting.allow_tie_close": False,
                "voting.announce_peer_events": False,
            }],
            complete=True,
        )
        self.assertEqual(schema_doc["version"], 1)
        self.assertEqual(lowered["defaults"]["values"]["voting"]["question"], "Next map?")
        self.assertEqual(lowered["defaults"]["values"]["voting"]["min_votes_to_close"], 3)
        self.assertIs(lowered["defaults"]["values"]["voting"]["allow_tie_close"], False)
        self.assertIs(lowered["server"]["values"]["voting"]["announce_peer_events"], False)
        # Private settings must NEVER leak into public defaults.
        self.assertNotIn("audit_tag", lowered["defaults"]["values"]["voting"])
        self.assertNotIn("announce_peer_events", lowered["defaults"]["values"]["voting"])

        # Negative settings checks
        for bad_layer in (
            {"voting.unknown": 1},
            {"voting.question": ""},
            {"voting.question": None},
            {"voting.min_votes_to_close": -1},
            {"voting.min_votes_to_close": 129},
            {"voting.min_votes_to_close": "2"},
            {"voting.allow_tie_close": "false"},
            {"voting.option1": "bad\nnewline"},
        ):
            with self.assertRaises(ValueError):
                rc.lower_settings(sdoc, [bad_layer], complete=True)

        # Reject malformed recipe fingerprint
        bad_recipe = copy.deepcopy(rc.assert_canonical_json_file(ROOT / "recipes" / "forma.base" / "recipe.json"))
        bad_recipe["fingerprint"] = "0" * 64
        with self.assertRaises(ValueError):
            rc.resolve_recipe_lock_bytes(bad_recipe)

    def test_windows_acl_precheck_supports_experience_none_profiles(self):
        with tempfile.TemporaryDirectory() as tmp:
            profile = Path(tmp) / "forma-base"
            profile.mkdir()
            (profile / "server.toml").write_text("schema = 1\n", encoding="utf-8")

            inspected = []

            def fake_inspect(target, expected_sid, current_identity):
                inspected.append(target)
                is_dir = target == profile
                return {
                    "path": str(target),
                    "isDir": is_dir,
                    "currentProcessIdentity": current_identity,
                    "currentOperatorSid": expected_sid,
                    "fileAttributes": [],
                    "fileAttributesRaw": 0,
                    "canOpenForRead": True,
                    "readError": None,
                    "canInspectSecurityDescriptor": True,
                    "securityDescriptorError": None,
                    "ownerSid": expected_sid,
                    "ownerMatchesOperator": True,
                    "aclInheritanceProtected": True,
                    "aces": [{
                        "type": "ALLOW",
                        "sid": expected_sid,
                        "mask": "0x001f01ff",
                        "flags": ["OBJECT_INHERIT", "CONTAINER_INHERIT"] if is_dir else [],
                    }],
                }

            with mock.patch.object(vf.os, "name", "nt"), \
                 mock.patch.object(vf, "current_windows_identity", return_value=("HOST\\user", "S-1-5-21-1-2-3-1001")), \
                 mock.patch.object(vf, "inspect_windows_acl", side_effect=fake_inspect):
                vf.verify_windows_profile_permissions(profile, has_experience=False)
                self.assertEqual(inspected, [profile, profile / "server.toml"])

                inspected.clear()
                vf.verify_windows_profile_permissions(profile, has_experience=True)
                self.assertEqual(
                    inspected,
                    [profile, profile / "server.toml", profile / "experience", profile / "operator"],
                )

    def test_cli_verify_all_and_deterministic_recipe_bundle(self):
        cli_env = os.environ.get("FORMA_CLI")
        if not cli_env:
            self.skipTest("FORMA_CLI not set")
        out = subprocess.check_output(
            [sys.executable, str(ROOT / "scripts" / "recipes.py"), "verify-all", "--cli", cli_env],
            text=True,
        )
        res = json.loads(out)
        self.assertTrue(res["ok"])
        self.assertEqual(res["sdkFingerprint"], tooling.SDK_FINGERPRINT)
        self.assertEqual(res["recipes"], ["forma.base", "forma.empty", "forma.voting"])
        self.assertTrue(all(res["negativeSettingsRejected"].values()))
        for rid in ("forma.base", "forma.empty", "forma.voting"):
            self.assertTrue(res["deployments"][rid]["repeatedDeterministic"])
            self.assertTrue(res["deployments"][rid]["unicodeSpacedValidated"])

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            a_dir, b_dir = root / "a", root / "b"
            a_zip, b_zip = root / "a.zip", root / "b.zip"
            for d, z in ((a_dir, a_zip), (b_dir, b_zip)):
                subprocess.check_call(
                    [
                        sys.executable,
                        str(ROOT / "scripts" / "recipes.py"),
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
            self.assertTrue((a_dir / "recipes" / "index.json").is_file())


if __name__ == "__main__":
    unittest.main()

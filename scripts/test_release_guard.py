"""Offline tests. No real tags, network calls, or release side effects."""
import json
from pathlib import Path
import unittest
from unittest.mock import patch

from release_guard import may_publish, previous_android_code
from verify_android_release import LAST_TEST_BUILD, RELEASE_CERT, android_version, release_build, verify_release


class AndroidRelease(unittest.TestCase):
    def test_build_tools_37_requires_one_pinned_v2_signer(self):
        info = "package: name='com.meshdesk.app' versionCode='102' versionName='0.12.22'\nnative-code: 'arm64-v8a'"
        signer = f"V2 Signer: certificate SHA-256 digest: {RELEASE_CERT}"
        output = f"V2 Signer: certificate DN: CN=Example\r\n{signer}\r\n"
        verify_release(output, info, "0.12.22", 102)

        legacy = signer.replace("V2 Signer:", "Signer #1")
        wrong = signer.replace(RELEASE_CERT, "0" * 64)
        for certs in (wrong, signer[:-1], signer.replace("V2 Signer:", "Unknown:"),
                      output + signer, output + legacy, legacy + "\n" + wrong,
                      output + wrong.replace("V2 Signer:", "Other signer:")):
            with self.subTest(certs=certs), self.assertRaises(ValueError):
                verify_release(certs, info, "0.12.22", 102)

    def test_rejects_wrong_build_even_with_matching_identity_and_version(self):
        signer = f"Signer #1 certificate SHA-256 digest: {RELEASE_CERT}"
        planned = LAST_TEST_BUILD + 1
        for code in (0, *range(85, LAST_TEST_BUILD + 1), planned + 1):
            info = f"package: name='com.meshdesk.app' versionCode='{code}' versionName='0.12.22'\nnative-code: 'arm64-v8a'"
            with self.subTest(code=code), self.assertRaises(ValueError):
                verify_release(signer, info, "0.12.22", planned)
        info = f"package: name='com.meshdesk.app' versionCode='{planned}' versionName='0.12.22'\nnative-code: 'arm64-v8a'"
        verify_release(signer, info, "0.12.22", planned)

    def test_release_exceeds_signed_test_and_previous_release_builds(self):
        version = "0.12.22"
        def planned(code, previous):
            return release_build(f"version: {version}+{code}\n", version, previous)
        for code in range(85, LAST_TEST_BUILD + 1):
            with self.subTest(code=code), self.assertRaises(ValueError):
                planned(code, 85)
        later = LAST_TEST_BUILD + 4
        for code in (later - 1, later):
            with self.subTest(code=code), self.assertRaises(ValueError):
                planned(code, later)
        self.assertEqual(planned(later + 1, later), later + 1)
        self.assertEqual(planned(LAST_TEST_BUILD + 1, 85), LAST_TEST_BUILD + 1)
        with self.assertRaises(ValueError):
            release_build(f"version: 0.12.21+{later}", version, 85)
        for spec in ("", "version: 0.12.22", "version: 0.12.22+0", "version: 0.12.22+-1"):
            with self.subTest(spec=spec), self.assertRaises(ValueError):
                android_version(spec)

    @patch("release_guard.subprocess.check_output")
    def test_previous_build_excludes_candidate_and_prereleases(self, command):
        command.side_effect = ["v0.12.9\nv0.12.38\nv0.12.39-rc1\nv0.12.37\n", "version: 0.12.21+85\n"]
        self.assertEqual(previous_android_code("v0.12.38"), 85)
        self.assertIn("refs/tags/v0.12.37:apps/mobile/pubspec.yaml", command.call_args.args[0])
        command.side_effect = ["v0.12.38\n"]
        with self.assertRaises(ValueError):
            previous_android_code("v0.12.38")

    def test_requires_the_published_identity_and_arm64(self):
        signer = f"Signer #1 certificate SHA-256 digest: {RELEASE_CERT}"
        info = "package: name='com.meshdesk.app' versionCode='99' versionName='1.2.3'\nnative-code: 'arm64-v8a'"
        verify_release(signer, info, "1.2.3", 99)
        for certs in ("", signer.replace(RELEASE_CERT, "0" * 64),
                      signer + "\n" + signer.replace("#1", "#2")):
            with self.subTest(certs=certs), self.assertRaises(ValueError):
                verify_release(certs, info, "1.2.3", 99)
        for bad in (info.replace(".app", ".dev"), info.replace("1.2.3", "0.0.1"),
                    info.replace("arm64-v8a", "x86"), info + "\napplication-debuggable"):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                verify_release(signer, bad, "1.2.3", 99)


class ReleaseGuard(unittest.TestCase):
    def test_checks_cannot_publish(self):
        for event, ref in [
            ("push", "refs/heads/main"),
            ("push", "refs/heads/develop"),
            ("push", "refs/heads/v1.2.3"),
            ("pull_request", "refs/pull/1/merge"),
            ("workflow_dispatch", "refs/tags/v1.2.3"),
        ]:
            with self.subTest(event=event, ref=ref):
                self.assertFalse(may_publish(event, ref, True, "1.2.3", "abc", "abc"))

    def test_only_new_matching_tag_on_current_main(self):
        self.assertTrue(may_publish("push", "refs/tags/v1.2.3", True, "1.2.3", "abc", "abc"))

    def test_reject_wrong_version_retag_and_other_branches(self):
        for tag, created, main in [
            ("v1.2.4", True, "abc"),
            ("v1.2.3-rc1", True, "abc"),
            ("v1.2.3", False, "abc"),
            ("v1.2.3", True, "def"),
            ("v1.2.3", True, ""),
        ]:
            with self.subTest(tag=tag, created=created, main=main), self.assertRaises(ValueError):
                may_publish("push", "refs/tags/" + tag, created, "1.2.3", "abc", main)


class ReleaseMetadata(unittest.TestCase):
    def test_versions_and_localized_notes(self):
        root = Path(__file__).resolve().parents[1]

        def read(name):
            return (root / name).read_text(encoding="utf8")

        versions = json.loads(read("versions.json"))
        notes = json.loads(read("release-notes.json"))
        self.assertEqual(notes["version"], versions["release"])
        self.assertIn(f'var bridgeVersion = "{versions["bridge"]}"', read("services/bridge/main.go"))
        self.assertIn(f'const relayVersion = "{versions["relay"]}"', read("services/relay/main.go"))
        self.assertIn(f'\nversion: {versions["mobile"]}+', read("apps/mobile/pubspec.yaml"))
        self.assertIn(f'Web v{versions["release"]}', read("apps/web/index.html"))
        self.assertIn(f"appVersion: '{versions['release']}'", read("apps/web/js/api.js"))
        for locale in ("zh", "en"):
            self.assertTrue(notes[locale])
            for entry in notes[locale]:
                for field in ("tag", "title", "desc"):
                    self.assertTrue(entry[field].strip(), (locale, field))


if __name__ == "__main__":
    unittest.main()

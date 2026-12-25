"""Offline tests. No real tags, network calls, or release side effects."""
import json
from pathlib import Path
import unittest

from release_guard import may_publish
from verify_android_release import RELEASE_CERT, verify_release


class AndroidRelease(unittest.TestCase):
    def test_requires_the_published_identity_and_arm64(self):
        signer = f"Signer #1 certificate SHA-256 digest: {RELEASE_CERT}"
        info = "package: name='com.meshdesk.app' versionCode='99' versionName='1.2.3'\nnative-code: 'arm64-v8a'"
        verify_release(signer, info, "1.2.3")
        for certs in ("", signer.replace(RELEASE_CERT, "0" * 64),
                      signer + "\n" + signer.replace("#1", "#2")):
            with self.subTest(certs=certs), self.assertRaises(ValueError):
                verify_release(certs, info, "1.2.3")
        for bad in (info.replace(".app", ".dev"), info.replace("1.2.3", "0.0.1"),
                    info.replace("arm64-v8a", "x86"), info + "\napplication-debuggable"):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                verify_release(signer, bad, "1.2.3")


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

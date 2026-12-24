"""Offline tests. No real tags, network calls, or release side effects."""
import json
from pathlib import Path
import unittest

from release_guard import may_publish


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

"""Decide whether this GitHub Actions event may build a signed release."""
import json
import os
from pathlib import Path
import re
import subprocess


def may_publish(event, ref, created, version, commit, main):
    if event != "push" or not ref.startswith("refs/tags/v"):
        return False
    if created is not True:
        raise ValueError("Release tags must be new")
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version) or ref != f"refs/tags/v{version}":
        raise ValueError("Tag must match the release in versions.json")
    if not commit or commit != main:
        raise ValueError("The tagged commit must be the current main tip")
    return True


def run():
    event, ref = os.environ["GITHUB_EVENT_NAME"], os.environ["GITHUB_REF"]
    created, commit, main = False, None, None
    if event == "push" and ref.startswith("refs/tags/v"):
        created = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text(encoding="utf8")).get("created")
        commit = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
        main = subprocess.check_output(
            ["git", "ls-remote", "--exit-code", "origin", "refs/heads/main"], text=True
        ).split()[0]
    version = json.loads(Path("versions.json").read_text(encoding="utf8"))["release"]
    allowed = may_publish(event, ref, created, version, commit, main)
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf8") as output:
        print("publish=" + str(allowed).lower(), file=output)
    print("Release tag verified" if allowed else "Checks only. Signing and publication disabled.")


if __name__ == "__main__":
    run()

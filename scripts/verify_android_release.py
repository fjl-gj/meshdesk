"""Verify the final APK before publishing. Uses public metadata only."""
import json
import os
from pathlib import Path
import re
import subprocess
import sys


# Public signing certificate of the shipped com.meshdesk.app APK.
RELEASE_CERT = "e014db1982a46910a28be08a57d87dafb5e05e67049f0f179ebaf9c913090a57"
# Local builds signed with the same key may already be on users' phones.
# Raise this floor when distributing another higher test build.
LAST_TEST_BUILD = 108
PUBSPEC = "apps/mobile/pubspec.yaml"


def android_version(pubspec):
    versions = re.findall(r"^version:[ \t]*([^\s#]+)", pubspec, re.M)
    if len(versions) != 1:
        raise ValueError("Expected one Android version in pubspec.yaml")
    match = re.fullmatch(r"(\d+\.\d+\.\d+)\+([1-9]\d*)", versions[0])
    if not match:
        raise ValueError("Expected versionName+versionCode in pubspec.yaml")
    return match[1], int(match[2])


def release_build(pubspec, version, previous_code):
    name, code = android_version(pubspec)
    if name != version:
        raise ValueError("Android version must match versions.json")
    floor = max(previous_code, LAST_TEST_BUILD)
    if code <= floor:
        raise ValueError(f"Android versionCode {code} must exceed {floor}")
    return code


def verify_release(certificates, badging, version, expected_code):
    # Build Tools 37 labels our APK's signer by scheme. Count every digest
    # before matching the label so an extra, unfamiliar signer cannot be ignored.
    digests = [line.strip() for line in certificates.splitlines()
               if "certificate sha-256 digest" in line.lower()]
    if len(digests) != 1 or not re.fullmatch(
            rf"(?:Signer #1|V2 Signer:) certificate SHA-256 digest: {RELEASE_CERT}",
            digests[0], re.I):
        raise ValueError("Unexpected Android signing certificate")
    package = re.search(r"^package: name='([^']+)' versionCode='(\d+)' versionName='([^']+)'", badging, re.M)
    if not package or package[1] != "com.meshdesk.app" or package[3] != version:
        raise ValueError("Unexpected Android application ID or version")
    if int(package[2]) != expected_code or expected_code <= 0:
        raise ValueError(f"Expected Android versionCode {expected_code}, got {package[2]}")
    if re.search(r"^application-debuggable", badging, re.M):
        raise ValueError("Debuggable Android application")
    if not re.search(r"^native-code:.*'arm64-v8a'", badging, re.M):
        raise ValueError("Android arm64 libraries missing")


if __name__ == "__main__":
    tools, apk, planned_code = sys.argv[1:]
    tools, apk = Path(tools), Path(apk)
    signer = tools / ("apksigner.bat" if os.name == "nt" else "apksigner")
    aapt = tools / ("aapt.exe" if os.name == "nt" else "aapt")
    root = Path(__file__).resolve().parents[1]
    version = json.loads((root / "versions.json").read_text(encoding="utf8"))["mobile"]
    code = release_build((root / PUBSPEC).read_text(encoding="utf8"), version, LAST_TEST_BUILD)
    if code != int(planned_code):
        raise ValueError("Android package does not match the approved release build")
    certs = subprocess.check_output([signer, "verify", "--print-certs", apk], encoding="utf8")
    info = subprocess.check_output([aapt, "dump", "badging", apk], encoding="utf8")
    verify_release(certs, info, version, code)
    print(f"Verified signed MeshDesk Go {version}+{code} arm64")

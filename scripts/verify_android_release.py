"""Verify the final APK before publishing. Uses public metadata only."""
import json
import os
from pathlib import Path
import re
import subprocess
import sys


# Public signing certificate of the shipped com.meshdesk.app APK.
RELEASE_CERT = "e014db1982a46910a28be08a57d87dafb5e05e67049f0f179ebaf9c913090a57"


def verify_release(certificates, badging, version):
    signers = re.findall(r"^Signer #(\d+) certificate SHA-256 digest: (\S+)\s*$",
                         certificates, re.M | re.I)
    if len(signers) != 1 or signers[0][0] != "1" or signers[0][1].lower() != RELEASE_CERT:
        raise ValueError("Unexpected Android signing certificate")
    package = re.search(r"^package: name='([^']+)' versionCode='(\d+)' versionName='([^']+)'", badging, re.M)
    if not package or package[1] != "com.meshdesk.app" or package[3] != version:
        raise ValueError("Unexpected Android application ID or version")
    if re.search(r"^application-debuggable", badging, re.M):
        raise ValueError("Debuggable Android application")
    if not re.search(r"^native-code:.*'arm64-v8a'", badging, re.M):
        raise ValueError("Android arm64 libraries missing")


if __name__ == "__main__":
    tools, apk = map(Path, sys.argv[1:])
    signer = tools / ("apksigner.bat" if os.name == "nt" else "apksigner")
    aapt = tools / ("aapt.exe" if os.name == "nt" else "aapt")
    root = Path(__file__).resolve().parents[1]
    version = json.loads((root / "versions.json").read_text(encoding="utf8"))["mobile"]
    certs = subprocess.check_output([signer, "verify", "--print-certs", apk], encoding="utf8")
    info = subprocess.check_output([aapt, "dump", "badging", apk], encoding="utf8")
    verify_release(certs, info, version)
    print(f"Verified signed MeshDesk Go {version} arm64")

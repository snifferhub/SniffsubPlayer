"""Exercise the Linux signer on a disposable copy of an iOS device IPA."""

import base64
from contextlib import chdir
import fnmatch
import os
from pathlib import Path
import plistlib
import re
import stat
import tempfile
from zipfile import ZipFile

import yaml

from prepare_ota import digest, load_profile, run


def unpack(ipa: Path, work: Path) -> Path:
    with ZipFile(ipa) as archive:
        for item in archive.infolist():
            if item.filename == "Payload/":
                continue
            path = Path(item.filename)
            if (not path.is_relative_to("Payload/SniffSubPlayer.app") or ".." in path.parts
                    or stat.S_ISLNK(item.external_attr >> 16)
                    or path.name == "embedded.mobileprovision" or path.suffix == ".appex"):
                raise ValueError("Expected an unsigned SniffSubPlayer IPA without extensions or links")
    run("unzip", "-q", str(ipa), "-d", str(work))
    return work / "Payload" / "SniffSubPlayer.app"


def prepare_app(app: Path, profile_path: Path, identity: bytes) -> dict:
    info_path = app / "Info.plist"
    info = plistlib.loads(info_path.read_bytes())
    if (info["CFBundleIdentifier"] != "com.snifferhub.SniffSubPlayer"
            or info["CFBundleExecutable"] != "SniffSubPlayer"
            or info["CFBundleSupportedPlatforms"] != ["iPhoneOS"]):
        raise ValueError("Unexpected iOS app identity or platform")

    profile = load_profile(profile_path)
    cert = run("openssl", "x509", "-outform", "DER", data=identity)
    if cert not in profile["DeveloperCertificates"]:
        raise ValueError("Certificate is not in the provisioning profile")
    run("openssl", "x509", "-noout", "-checkend", "0", data=identity)

    bundle_id = os.environ["IOS_BUNDLE_ID"] or info["CFBundleIdentifier"]
    if not re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+", bundle_id):
        raise ValueError("Invalid Bundle ID")
    team = profile["TeamIdentifier"][0]
    app_id = f"{profile['ApplicationIdentifierPrefix'][0]}.{bundle_id}"
    allowed = profile["Entitlements"]
    if (allowed["com.apple.developer.team-identifier"] != team
            or not fnmatch.fnmatchcase(app_id, allowed["application-identifier"])
            or not any(fnmatch.fnmatchcase(app_id, group) for group in allowed["keychain-access-groups"])):
        raise ValueError("Profile does not allow the requested team, app or keychain group")
    info["CFBundleIdentifier"] = bundle_id
    info_path.write_bytes(plistlib.dumps(info))
    (app / "embedded.mobileprovision").write_bytes(profile_path.read_bytes())
    return {
        "application-identifier": app_id,
        "com.apple.developer.team-identifier": team,
        "keychain-access-groups": [app_id],
        "get-task-allow": False,
    }


def verify_signature(signer: str, app: Path, entitlements: dict) -> None:
    executable = app / "SniffSubPlayer"
    run(signer, "verify", str(executable))
    report = yaml.safe_load(run(signer, "print-signature-info", str(executable)))
    if not report or not (app / "_CodeSignature" / "CodeResources").is_file():
        raise ValueError("Missing signature or resource seal")
    bundle_id = plistlib.loads((app / "Info.plist").read_bytes())["CFBundleIdentifier"]
    for entry in report:
        signature = entry["entity"]["mach_o"]["signature"]
        directory = signature["code_directory"]
        signers = signature["cms"]["signers"]
        if (directory["identifier"] != bundle_id
                or directory["team_name"] != entitlements["com.apple.developer.team-identifier"]
                or len(signers) != 1 or not signers[0]["signature_verifies"]):
            raise ValueError("Unexpected signing identity or invalid CMS signature")
        for field in ("entitlements_plist", "entitlements_der_plist"):
            if plistlib.loads("\n".join(signature[field]).encode()) != entitlements:
                raise ValueError(f"Signed {field} differs from the requested entitlements")


def main() -> None:
    os.umask(0o077)
    runner_temp = Path(os.environ["RUNNER_TEMP"])
    signer = os.environ["SIGNER"]
    source = "this ARM64 build" if os.environ["BUILD_RESULT"] == "success" else "v1.0.15 (signing only)"
    print(f"Signing input: {source}", flush=True)
    with tempfile.TemporaryDirectory(dir=runner_temp) as temporary:
        work = Path(temporary)
        profile = work / "profile.mobileprovision"
        profile.write_bytes(base64.b64decode(os.environ.pop("IOS_PROVISIONING_PROFILE_BASE64"), validate=True))
        p12 = base64.b64decode(os.environ.pop("IOS_CERT_P12_BASE64"), validate=True)
        password = os.environ.pop("IOS_CERT_PASSWORD")
        app = unpack(runner_temp / "unsigned.ipa", work)
        # Use OpenSSL to read modern PKCS#12 encryption. Keep the private key in a pipe.
        identity = run(
            "openssl", "pkcs12", "-clcerts", "-nodes", "-passin", "env:IOS_CERT_PASSWORD",
            data=p12, env={**os.environ, "IOS_CERT_PASSWORD": password},
        )
        entitlements = prepare_app(app, profile, identity)
        path = work / "entitlements.plist"
        path.write_bytes(plistlib.dumps(entitlements))
        run(signer, "sign", "--timestamp-url", "none", "--pem-file", "/dev/stdin",
            "--entitlements-xml-file", str(path), str(app), data=identity)
        verify_signature(signer, app, entitlements)
        signed = work / "signed.ipa"
        with chdir(work):
            run("zip", "-qry", str(signed), "Payload")
        run("unzip", "-tq", str(signed))
        with Path(os.environ["GITHUB_STEP_SUMMARY"]).open("a") as summary:
            summary.write(f"Verified Linux signature and XML/DER entitlements on {source}.\n\n")
            summary.write(f"Temporary signed IPA SHA-256: {digest(signed)}\n")


if __name__ == "__main__":
    main()

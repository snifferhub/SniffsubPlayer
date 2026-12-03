"""Sign an existing device IPA on macOS and optionally publish an OTA release."""

import argparse
from datetime import datetime, timezone
import fnmatch
import getpass
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import secrets
import shlex
import shutil
import subprocess
import tempfile
from zipfile import ZipFile


ROOT = Path(__file__).resolve().parents[2]
IPA_NAME = "SniffSubPlayer-iOS-adhoc.ipa"
UNSIGNED_NAME = "SniffSubPlayer-iOS-unsigned.ipa"


def run(*command: str, data: bytes | None = None, env: dict | None = None) -> bytes:
    result = subprocess.run(command, input=data, capture_output=True, env=env)
    if result.returncode:
        raise RuntimeError(f"{Path(command[0]).name} failed:\n{result.stderr.decode(errors='replace')}")
    return result.stdout


def github(*arguments: str) -> dict:
    return json.loads(run("gh", *arguments))


def digest(path: Path) -> str:
    with path.open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest()


def load_profile(path: Path) -> dict:
    profile = plistlib.loads(run(
        "openssl", "cms", "-verify", "-inform", "DER", "-in", str(path), "-noverify",
    ))
    if not profile.get("ProvisionedDevices") or profile.get("ProvisionsAllDevices"):
        raise ValueError("An Ad Hoc profile with registered devices is required")
    if profile["Entitlements"].get("get-task-allow", False):
        raise ValueError("A development profile cannot be used for this distribution")
    if profile["ExpirationDate"].replace(tzinfo=timezone.utc) <= datetime.now(timezone.utc):
        raise ValueError("The provisioning profile has expired")
    return profile


def download_ipa(repository: str, tag: str | None, directory: Path) -> Path:
    arguments = ["release", "view", "--repo", repository, "--json", "tagName,isDraft,isPrerelease"]
    if tag:
        arguments.append(tag)
    release = github(*arguments)
    if release["isDraft"] or release["isPrerelease"]:
        raise ValueError("Choose a published stable source release")
    if not re.fullmatch(r"v\d+\.\d+\.\d+", release["tagName"]):
        raise ValueError("Choose a semantic source release tag")
    run("gh", "release", "download", release["tagName"], "--repo", repository,
        "--pattern", UNSIGNED_NAME, "--pattern", "SHA256SUMS.txt", "--dir", str(directory))
    ipa = directory / UNSIGNED_NAME
    expected = []
    for line in (directory / "SHA256SUMS.txt").read_text().splitlines():
        fields = line.split()
        if len(fields) == 2 and fields[1].lstrip("*") == UNSIGNED_NAME:
            expected.append(fields[0])
    if expected != [digest(ipa)]:
        raise ValueError("The downloaded IPA does not match its release checksum")
    with ZipFile(ipa) as archive:
        plists = [name for name in archive.namelist()
                  if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", name)]
        if len(plists) != 1:
            raise ValueError("Expected one app Info.plist")
        info = plistlib.loads(archive.read(plists[0]))
    if f"v{info['CFBundleShortVersionString']}" != release["tagName"]:
        raise ValueError("The source release tag does not match the IPA version")
    return ipa


def sign(args: argparse.Namespace, ipa: Path, profile: dict, work: Path, password: str) -> dict:
    with ZipFile(ipa) as archive:
        names = archive.namelist()
        if any(Path(name).is_absolute() or ".." in Path(name).parts for name in names):
            raise ValueError("IPA contains unsafe paths")
        if any(name.endswith("/embedded.mobileprovision") or ".appex/" in name for name in names):
            raise ValueError("Use the unsigned IPA without app extensions")
    unpacked = work / "unpacked"
    run("ditto", "-x", "-k", str(ipa), str(unpacked))
    apps = list((unpacked / "Payload").glob("*.app"))
    if len(apps) != 1 or list(apps[0].rglob("*.app")):
        raise ValueError("Expected one app without nested apps")
    app = apps[0]
    info_path = app / "Info.plist"
    info = plistlib.loads(info_path.read_bytes())
    if info.get("CFBundleSupportedPlatforms") != ["iPhoneOS"]:
        raise ValueError("Expected an iPhoneOS device IPA")
    if info.get("CFBundleIdentifier") != "com.snifferhub.SniffSubPlayer":
        raise ValueError("Expected the original SniffSubPlayer bundle identifier")
    bundle_id = args.bundle_id or info["CFBundleIdentifier"]
    if not re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+", bundle_id):
        raise ValueError("Invalid bundle identifier")
    entitlements = profile["Entitlements"]
    prefix = profile["ApplicationIdentifierPrefix"][0]
    application_id = f"{prefix}.{bundle_id}"
    if not fnmatch.fnmatchcase(application_id, entitlements["application-identifier"]):
        raise ValueError(
            "This profile does not allow the app's Bundle ID. "
            "Supply --bundle-id explicitly to prepare a separate installation."
        )
    team = profile["TeamIdentifier"][0]
    if entitlements["com.apple.developer.team-identifier"] != team:
        raise ValueError("Profile team identifiers do not match")
    if not any(fnmatch.fnmatchcase(application_id, group)
               for group in entitlements.get("keychain-access-groups", [])):
        raise ValueError("Profile does not allow the app's keychain group")
    version = str(info["CFBundleShortVersionString"])
    build = str(info["CFBundleVersion"])
    if not re.fullmatch(r"\d+\.\d+\.\d+", version) or not re.fullmatch(r"[1-9]\d*", build):
        raise ValueError("Expected semantic version and positive build number")
    info["CFBundleIdentifier"] = bundle_id
    info_path.write_bytes(plistlib.dumps(info))
    shutil.copyfile(args.profile, app / "embedded.mobileprovision")
    signing_entitlements = {
        "application-identifier": application_id,
        "com.apple.developer.team-identifier": team,
        "keychain-access-groups": [application_id],
        "get-task-allow": False,
    }
    entitlement_path = work / "entitlements.plist"
    entitlement_path.write_bytes(plistlib.dumps(signing_entitlements))
    keychain_password = secrets.token_urlsafe(32)
    environment = {**os.environ, "OTA_P12_PASSWORD": password, "OTA_KEY_PASSWORD": keychain_password}
    certificate_pem = run(
        "openssl", "pkcs12", "-in", str(args.certificate), "-passin", "env:OTA_P12_PASSWORD",
        "-nokeys", "-clcerts", env=environment,
    )
    certificate_der = run("openssl", "x509", "-outform", "DER", data=certificate_pem)
    if certificate_der not in profile["DeveloperCertificates"]:
        raise ValueError("The P12 certificate is not allowed by the provisioning profile")
    run("openssl", "x509", "-checkend", "0", "-noout", data=certificate_pem)
    certificate_expiry = run("openssl", "x509", "-enddate", "-noout", data=certificate_pem)
    certificate_expiry = datetime.strptime(
        certificate_expiry.decode().strip().removeprefix("notAfter="), "%b %d %H:%M:%S %Y %Z",
    ).replace(tzinfo=timezone.utc)
    identity = hashlib.sha1(certificate_der).hexdigest().upper()
    compatible_p12 = work / "identity.p12"
    certificate_path = work / "certificate.pem"
    certificate_path.write_bytes(certificate_pem)
    issuer = run("openssl", "x509", "-issuer", "-noout", data=certificate_pem).decode()
    generation = re.search(r"\bOU\s*=\s*(G[0-9]+)(?:,|$)", issuer)
    intermediate_path = None
    if "Apple Worldwide Developer Relations Certification Authority" in issuer and generation:
        intermediate_path = work / "apple-intermediate.cer"
        intermediate_path.write_bytes(run(
            "curl", "--fail", "--silent", "--show-error", "--location",
            "--proto", "=https", "--proto-redir", "=https", "--max-time", "30",
            f"https://www.apple.com/certificateauthority/AppleWWDRCA{generation[1]}.cer",
        ))
    key_material = run(
        "openssl", "pkcs12", "-in", str(args.certificate), "-passin", "env:OTA_P12_PASSWORD",
        "-nodes", env=environment,
    )
    run("openssl", "pkcs12", "-export", "-in", str(certificate_path),
        "-inkey", "/dev/stdin", "-out", str(compatible_p12),
        "-passout", "env:OTA_KEY_PASSWORD", "-keypbe", "PBE-SHA1-3DES",
        "-certpbe", "PBE-SHA1-3DES", "-macalg", "sha1", data=key_material, env=environment)
    del key_material
    keychain = str(work / "signing.keychain-db")
    original_keychains = shlex.split(run("security", "list-keychains", "-d", "user").decode())
    run("security", "create-keychain", "-p", keychain_password, keychain)
    try:
        run("security", "list-keychains", "-d", "user", "-s", keychain, *original_keychains)
        run("security", "unlock-keychain", "-p", keychain_password, keychain)
        run("security", "set-keychain-settings", "-lut", "3600", keychain)
        if intermediate_path is not None:
            run("security", "import", str(intermediate_path), "-k", keychain)
        run("security", "import", str(compatible_p12), "-k", keychain,
            "-P", keychain_password, "-T", "/usr/bin/codesign")
        run("security", "set-key-partition-list", "-S", "apple-tool:,apple:,codesign:",
            "-s", "-k", keychain_password, keychain)
        identities = run("security", "find-identity", "-v", "-p", "codesigning", keychain).decode()
        if identity not in identities:
            raise ValueError("The temporary keychain has no trusted matching signing identity")
        nested = [path for path in app.rglob("*")
                  if path.suffix in {".framework", ".dylib"} and not path.is_symlink()]
        for binary in sorted(nested, key=lambda path: len(path.parts), reverse=True):
            run("codesign", "--force", "--sign", identity, "--keychain", keychain,
                "--timestamp=none", str(binary))
        run("codesign", "--force", "--sign", identity, "--keychain", keychain,
            "--timestamp=none", "--generate-entitlement-der",
            "--entitlements", str(entitlement_path), str(app))
        run("codesign", "--verify", "--deep", "--strict", str(app))
        actual_entitlements = plistlib.loads(run(
            "codesign", "--display", "--entitlements", ":-", str(app),
        ))
        if actual_entitlements != signing_entitlements:
            raise ValueError("Signed entitlements do not match the requested entitlements")
        run("ditto", "-c", "-k", "--norsrc", "--keepParent",
            str(unpacked / "Payload"), str(args.output / IPA_NAME))
    finally:
        try:
            run("security", "list-keychains", "-d", "user", "-s", *original_keychains)
        finally:
            run("security", "delete-keychain", keychain)
    return {
        "repository": args.repository,
        "tag": f"v{version}",
        "version": version,
        "build": build,
        "bundleIdentifier": bundle_id,
        "teamIdentifier": team,
        "expiresAt": min(profile["ExpirationDate"].replace(tzinfo=timezone.utc),
                         certificate_expiry).isoformat(),
        "sha256": digest(args.output / IPA_NAME),
    }


def verify_existing_release(args: argparse.Namespace, metadata: dict, release: dict) -> None:
    if release["draft"] or release["prerelease"]:
        raise ValueError("An existing draft or prerelease requires manual review")
    raw = run("gh", "release", "download", metadata["tag"], "--repo",
              args.repository, "--pattern", "ota.json", "--output", "-")
    previous = json.loads(raw)
    for key in ("repository", "tag", "version", "build", "bundleIdentifier", "teamIdentifier"):
        if previous.get(key) != metadata[key]:
            raise ValueError(f"The existing OTA release has different {key}")
    if datetime.fromisoformat(previous["expiresAt"]) <= datetime.now(timezone.utc):
        raise ValueError("The existing signed release has expired; publish a new version")
    assets = {asset["name"]: asset for asset in release["assets"]}
    if set(assets) != {IPA_NAME, "ota.json", "SHA256SUMS.txt"}:
        raise ValueError("The existing OTA release has unexpected assets")
    if any(asset["state"] != "uploaded" for asset in assets.values()):
        raise ValueError("The existing OTA release has incomplete uploads")
    if assets[IPA_NAME].get("digest") != f"sha256:{previous['sha256']}":
        raise ValueError("The existing signed IPA does not match its metadata")
    if assets["ota.json"].get("digest") != f"sha256:{hashlib.sha256(raw).hexdigest()}":
        raise ValueError("The existing OTA metadata digest does not match")


def publish(args: argparse.Namespace, metadata: dict) -> bool:
    repository = github("api", f"repos/{args.repository}")
    if repository["private"]:
        raise ValueError("OTA downloads require a public release repository")
    pages = json.loads(run(
        "gh", "api", "--paginate", "--slurp", f"repos/{args.repository}/releases?per_page=100",
    ))
    releases = [release for page in pages for release in page]
    existing = next((release for release in releases if release["tag_name"] == metadata["tag"]), None)
    if existing is not None:
        if args.reuse_existing_release:
            verify_existing_release(args, metadata, existing)
            return False
        raise ValueError("This release already exists; do not overwrite a signed OTA release")
    for release in releases:
        if release["draft"] or release["prerelease"]:
            continue
        if not any(asset["name"] == "ota.json" for asset in release["assets"]):
            continue
        previous = github("release", "download", release["tag_name"], "--repo",
                          args.repository, "--pattern", "ota.json", "--output", "-")
        if (previous["bundleIdentifier"], previous["teamIdentifier"]) != (
            metadata["bundleIdentifier"], metadata["teamIdentifier"],
        ):
            raise ValueError("Changing signing identity would break the existing OTA installation")
        if int(previous["build"]) >= int(metadata["build"]):
            raise ValueError("OTA updates must increase the installed build number")
    run("gh", "api", f"repos/{args.repository}/git/ref/tags/{metadata['tag']}")
    run("gh", "release", "create", metadata["tag"], "--repo", args.repository,
        "--verify-tag", "--draft", "--title", metadata["version"],
        "--notes-file", str(args.output / "release-notes.md"),
        str(args.output / IPA_NAME), str(args.output / "ota.json"),
        str(args.output / "SHA256SUMS.txt"))
    run("gh", "release", "edit", metadata["tag"], "--repo", args.repository,
        "--draft=false", "--latest")
    return True


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--certificate", type=Path, required=True)
    parser.add_argument("--profile", type=Path, required=True)
    parser.add_argument("--ipa", type=Path)
    parser.add_argument("--source-repository", default="snifferhub/SniffSubPlayer-Releases")
    parser.add_argument("--source-tag")
    parser.add_argument("--repository", default="snifferhub/SniffsubPlayer")
    parser.add_argument("--site-url", default="https://snifferhub.github.io/SniffsubPlayer/")
    parser.add_argument("--bundle-id")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--publish", action="store_true")
    parser.add_argument("--reuse-existing-release", action="store_true")
    args = parser.parse_args()
    args.output = args.output.expanduser().resolve()
    if args.output.is_relative_to(ROOT):
        parser.error("Keep signed output outside the source repository")
    for repository in (args.repository, args.source_repository):
        if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repository):
            parser.error("Invalid repository")
    if args.source_tag and not re.fullmatch(r"v\d+\.\d+\.\d+", args.source_tag):
        parser.error("Source tag must be a semantic version such as v1.0.4")
    if args.reuse_existing_release and not args.publish:
        parser.error("--reuse-existing-release requires --publish")
    profile = load_profile(args.profile)
    password = os.environ.get("IOS_CERTIFICATE_PASSWORD")
    if password is None:
        password = getpass.getpass("P12 password: ")
    output = args.output
    if output.exists():
        parser.error("Output directory already exists; choose a new directory")
    with tempfile.TemporaryDirectory(prefix="sniffsub-ota-") as temporary:
        work = Path(temporary)
        args.output = work / "output"
        args.output.mkdir()
        ipa = args.ipa or download_ipa(args.source_repository, args.source_tag, work)
        metadata = sign(args, ipa, profile, work, password)
        if args.source_tag and metadata["tag"] != args.source_tag:
            raise ValueError("The IPA version does not match the requested source tag")
        metadata_path = args.output / "ota.json"
        metadata_path.write_text(json.dumps(metadata, indent=2) + "\n", encoding="utf-8")
        run("python3", str(ROOT / ".github/scripts/ota_site.py"),
            "--metadata", str(metadata_path), "--site-url", args.site_url,
            "--output", str(args.output / "site"))
        checksum_paths = [args.output / IPA_NAME, metadata_path]
        (args.output / "SHA256SUMS.txt").write_text(
            "".join(f"{digest(path)}  {path.name}\n" for path in checksum_paths), encoding="utf-8",
        )
        notes = (
            f"iOS / iPadOS Ad Hoc · {metadata['version']}\n\n"
            f"安装与更新：{args.site_url}\n\n"
            "仅支持描述文件登记的设备。签名 IPA 内嵌描述文件和公开证书，不包含 P12 或私钥。\n\n"
            f"原版更新记录：https://github.com/{args.source_repository}/releases/tag/{metadata['tag']}\n\n"
            f"<!-- sniffsub-release build={metadata['build']} -->\n"
        )
        (args.output / "release-notes.md").write_text(notes, encoding="utf-8")
        shutil.copytree(args.output, output)
    args.output = output
    published = publish(args, metadata) if args.publish else False
    print(json.dumps({
        "output": str(args.output),
        "published": published,
        "reusedRelease": args.publish and not published,
        **metadata,
    }, indent=2))


if __name__ == "__main__":
    main()

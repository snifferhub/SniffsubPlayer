"""Read Actions Secrets into temporary files and run the macOS OTA signer."""

import base64
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def main() -> None:
    required = ("IOS_CERT_P12_BASE64", "IOS_CERT_PASSWORD", "IOS_PROVISIONING_PROFILE_BASE64")
    for name in required:
        if not os.environ.get(name):
            raise ValueError(f"Missing Actions Secret: {name}")
    os.umask(0o077)
    runner_temp = Path(os.environ["RUNNER_TEMP"])
    repository = os.environ["GITHUB_REPOSITORY"]
    owner, repository_name = repository.split("/")
    site_url = os.environ.get("IOS_OTA_BASE_URL") or f"https://{owner}.github.io/{repository_name}/"
    output = runner_temp / "sniffsub-ota-output"
    with tempfile.TemporaryDirectory(prefix="sniffsub-ci-sign-", dir=runner_temp) as temporary:
        material = Path(temporary)
        certificate = material / "certificate.p12"
        profile = material / "profile.mobileprovision"
        certificate.write_bytes(base64.b64decode(os.environ["IOS_CERT_P12_BASE64"], validate=True))
        profile.write_bytes(base64.b64decode(
            os.environ["IOS_PROVISIONING_PROFILE_BASE64"], validate=True,
        ))
        environment = dict(os.environ)
        environment.pop("IOS_CERT_P12_BASE64")
        environment.pop("IOS_PROVISIONING_PROFILE_BASE64")
        environment["IOS_CERTIFICATE_PASSWORD"] = environment.pop("IOS_CERT_PASSWORD")
        environment["TMPDIR"] = str(material)
        command = [
            sys.executable, str(Path(__file__).with_name("prepare_ota.py")),
            "--certificate", str(certificate), "--profile", str(profile),
            "--repository", repository, "--site-url", site_url,
            "--output", str(output), "--publish", "--reuse-existing-release",
        ]
        if source_tag := os.environ.get("SOURCE_TAG"):
            command.extend(["--source-tag", source_tag])
        if bundle_id := os.environ.get("IOS_BUNDLE_ID"):
            command.extend(["--bundle-id", bundle_id])
        subprocess.run(command, check=True, env=environment)
    metadata = json.loads((output / "ota.json").read_text())
    with Path(os.environ["GITHUB_STEP_SUMMARY"]).open("a") as summary:
        summary.write(
            f"Validated Ad Hoc signing for {metadata['tag']}.\n\n"
            f"Release: https://github.com/{repository}/releases/tag/{metadata['tag']}\n\n"
            "An existing matching public release is preserved; new versions are published.\n"
        )


if __name__ == "__main__":
    main()

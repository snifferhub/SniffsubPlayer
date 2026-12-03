"""Render an HTTPS OTA installation page from public release metadata."""

import argparse
from datetime import datetime, timezone
import html
import json
from pathlib import Path
import plistlib
import re
from urllib.parse import quote, urlparse


IPA_NAME = "SniffSubPlayer-iOS-adhoc.ipa"


def render(metadata: dict, site_url: str, output: Path) -> None:
    repository = metadata["repository"]
    version = metadata["version"]
    build = metadata["build"]
    tag = metadata["tag"]
    bundle_id = metadata["bundleIdentifier"]
    if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repository):
        raise ValueError("Invalid repository")
    if not re.fullmatch(r"\d+\.\d+\.\d+", version) or tag != f"v{version}":
        raise ValueError("Expected a semantic release tag matching the app version")
    if not re.fullmatch(r"[1-9]\d*", build):
        raise ValueError("Invalid build number")
    if not re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+", bundle_id):
        raise ValueError("Invalid bundle identifier")
    site = urlparse(site_url)
    if site.scheme != "https" or not site.netloc or site.query or site.fragment:
        raise ValueError("The installation site must have an HTTPS URL without query or fragment")
    expires = datetime.fromisoformat(metadata["expiresAt"])
    if expires.tzinfo is None:
        raise ValueError("Expiry must include a timezone")
    asset_url = f"https://github.com/{repository}/releases/download/{tag}/{IPA_NAME}"
    manifest_url = f"{site_url.rstrip('/')}/{tag}/manifest.plist"
    install_url = f"itms-services://?action=download-manifest&url={quote(manifest_url, safe='')}"
    manifest = {
        "items": [{
            "assets": [{"kind": "software-package", "url": asset_url}],
            "metadata": {
                "bundle-identifier": bundle_id,
                "bundle-version": build,
                "kind": "software",
                "title": "SniffSubPlayer",
            },
        }],
    }
    version_dir = output / tag
    version_dir.mkdir(parents=True, exist_ok=True)
    (version_dir / "manifest.plist").write_bytes(plistlib.dumps(manifest))
    expired = expires <= datetime.now(timezone.utc)
    button = (
        '<p class="install">签名已过期</p>' if expired else
        f'<a class="install" href="{html.escape(install_url, quote=True)}">安装 / 更新</a>'
    )
    page = f"""<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="referrer" content="no-referrer">
<title>SniffSubPlayer</title>
<style>
:root {{ color-scheme: light dark; font-family: -apple-system, BlinkMacSystemFont, sans-serif; }}
body {{ margin: 0; min-height: 100svh; display: grid; place-items: center; }}
main {{ max-width: 28rem; padding: 2rem; }}
h1 {{ font-size: 2rem; letter-spacing: -.04em; margin-bottom: .5rem; }}
p {{ line-height: 1.6; }}
.install {{ display: block; padding: 1rem; margin: 2rem 0; border-radius: 1rem;
background: #1672e8; color: white; text-align: center; text-decoration: none; font-weight: 600; }}
small {{ opacity: .7; }}
a {{ color: #1672e8; }}
</style>
</head>
<body><main>
<h1>SniffSubPlayer</h1>
<p>{html.escape(version)} · iOS / iPadOS</p>
{button}
<p>在 Safari 中打开，仅支持已登记的设备。</p>
<p><a href="https://github.com/{repository}/releases/tag/{tag}">更新记录</a></p>
<small>签名到期：{html.escape(expires.strftime('%Y-%m-%d %H:%M UTC'))}</small>
</main></body>
</html>
"""
    (output / "index.html").write_text(page, encoding="utf-8")
    (output / ".nojekyll").touch()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--metadata", type=Path, required=True)
    parser.add_argument("--site-url", required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    render(json.loads(args.metadata.read_text(encoding="utf-8")), args.site_url, args.output)


if __name__ == "__main__":
    main()

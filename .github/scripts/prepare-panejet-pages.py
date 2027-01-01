"""Stage the homepage and a byte-for-byte copy of the current Release appcast."""

import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time
import xml.etree.ElementTree as ET


REPOSITORY = "vein-cyber/panejet"
SITE = Path(".github/pages")
APPCAST = "appcast.xml"
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def require(condition, message):
    if not condition:
        sys.exit(message)


def release_asset(release, name):
    assets = [asset for asset in release["assets"] if asset["name"] == name]
    require(
        len(assets) == 1 and assets[0]["state"] == "uploaded",
        f"Missing published asset: {name}",
    )
    return assets[0]


def appcast_item(feed):
    items = ET.fromstring(feed).findall("./channel/item")
    require(len(items) == 1, "Expected a single appcast item")
    return items[0]


def stage(destination):
    require(
        SITE.is_dir() and not SITE.is_symlink() and not SITE.parent.is_symlink(),
        "Missing or invalid Pages directory",
    )
    for path in SITE.rglob("*"):
        require(not path.is_symlink() and (path.is_file() or path.is_dir()), f"Invalid Pages asset: {path}")
    require((SITE / "index.html").is_file(), "Missing Pages index.html")
    require(not (SITE / APPCAST).exists(), "The appcast must come from the published Release")

    release = json.loads(subprocess.check_output(["gh", "api", f"repos/{REPOSITORY}/releases/latest"]))
    tag = release["tag_name"]
    require(
        not release["draft"]
        and not release["prerelease"]
        and re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+(?:-cn\.[0-9]+)?", tag),
        "Expected a current published PaneJet Release",
    )
    requested_tag = os.getenv("REQUESTED_TAG")
    require(not requested_tag or requested_tag == tag, f"Only the current published release ({tag}) can be redeployed")

    asset = release_asset(release, APPCAST)
    archive = release_asset(release, f"PaneJet-{tag}-macos-universal.zip")
    feed = subprocess.check_output([
        "gh", "api", f"repos/{REPOSITORY}/releases/assets/{asset['id']}",
        "-H", "Accept: application/octet-stream",
    ])
    digest = hashlib.sha256(feed).hexdigest()
    require(asset["digest"] == f"sha256:{digest}", "Published appcast digest mismatch")

    item = appcast_item(feed)
    enclosure = item.find("enclosure")
    archive_url = f"https://github.com/{REPOSITORY}/releases/download/{tag}/{archive['name']}"
    require(
        item.findtext(f"{SPARKLE}shortVersionString") == tag[1:]
        and enclosure is not None
        and enclosure.get("url") == archive_url
        and enclosure.get("length") == str(archive["size"])
        and enclosure.get(f"{SPARKLE}edSignature")
        and b"<!-- sparkle-signatures:" in feed,
        "Published appcast does not match the signed PaneJet release archive",
    )

    # GitHub's latest-release selection can change independently of Sparkle's
    # build ordering. Check the deployed feed before replacing it.
    live_feed = subprocess.check_output([
        "curl", "--fail", "--silent", "--show-error", "--retry", "3", "--max-time", "30",
        "-H", "Cache-Control: no-cache",
        f"https://vein-cyber.github.io/panejet/{APPCAST}?check={time.time_ns()}",
    ])
    build = int(item.findtext(f"{SPARKLE}version"))
    live_build = int(appcast_item(live_feed).findtext(f"{SPARKLE}version"))
    require(build > live_build or feed == live_feed, "Refusing to roll back or replace a published appcast build")

    shutil.copytree(SITE, destination)
    (destination / APPCAST).write_bytes(feed)
    print(f"Staged Pages with {tag} appcast (sha256:{digest})")


if __name__ == "__main__":
    stage(Path(sys.argv[1]))

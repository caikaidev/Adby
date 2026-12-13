"""Update the local cask only from a verified public Adby release in the selected channel."""
import hashlib
import json
import os
import subprocess
import plistlib
import re
import tempfile
import urllib.request
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CASKS = ROOT / "Casks"
TEMPLATE = ROOT / "scripts/adby.rb.in"
REPO = "caikaidev/Adby"
RELEASES = f"repos/{REPO}/releases?per_page=100"
VERSION = r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}"


DEV_VERSION = VERSION + r"-dev\.[1-9][0-9]*"


def version_key(version):
    return tuple(map(int, version.replace("-dev.", ".").split(".")))


def latest(releases, *, dev):
    pattern = DEV_VERSION if dev else VERSION
    candidates = (
        r for r in releases
        if not r["draft"] and r["published_at"] and r["prerelease"] == dev
        and re.fullmatch("v" + pattern, r["tag_name"])
    )
    return max(candidates, key=lambda r: version_key(r["tag_name"][1:]), default=None)


def download(release, name, path):
    url = f"https://github.com/{REPO}/releases/download/{release['tag_name']}/{name}"
    assets = [a for a in release["assets"] if a["name"] == name and a["state"] == "uploaded"]
    if len(assets) != 1 or assets[0]["browser_download_url"] != url:
        raise ValueError(f"Expected one published asset at {url}")
    sha = hashlib.sha256()
    with urllib.request.urlopen(url, timeout=90) as response, path.open("wb") as out:
        while chunk := response.read(1024 * 1024):
            sha.update(chunk)
            out.write(chunk)
    if assets[0].get("digest") != "sha256:" + sha.hexdigest():
        raise ValueError(f"GitHub digest mismatch for {name}")
    return sha.hexdigest()


def sync(release, cask, *, dev=False):
    if not release or release["draft"] or release["prerelease"] != dev or not release["published_at"]:
        return "No published release in this channel"
    token = "adby@dev" if dev else "adby"
    pattern = DEV_VERSION if dev else VERSION
    tag = release["tag_name"]
    if not re.fullmatch("v" + pattern, tag):
        raise ValueError("Unexpected tag for this release channel")
    version = tag[1:]
    name = f"adby-{version}-macos-universal.zip"
    if cask.exists():
        installed = cask.read_text()
        current = re.search(r'^  version "(' + pattern + r')"$', installed, re.M)
        if not current:
            raise ValueError("Cannot determine current cask version")
        if current[1] == version:
            # The original preview was arm64 only. Preserve the exact published
            # file and checksum until a newer universal build replaces it.
            if "-macos-arm64.zip" in installed:
                name = f"adby-{version}-macos-arm64.zip"
            digest = next((a.get("digest") for a in release["assets"] if a["name"] == name), None)
            checksum = re.search(r'^  sha256 "([0-9a-f]{64})"$', installed, re.M)
            if not checksum or "sha256:" + checksum[1] != digest:
                raise ValueError("Existing version has changed or lost its ZIP")
            return "Already current"
        if version_key(current[1]) > version_key(version):
            return "Ignoring an older release"

    with tempfile.TemporaryDirectory() as tmp:
        archive = Path(tmp) / name
        sidecar = Path(tmp) / (name + ".sha256")
        download(release, sidecar.name, sidecar)
        digest = download(release, name, archive)
        if sidecar.read_text().split() != [digest, name]:
            raise ValueError("Release checksum mismatch")
        with zipfile.ZipFile(archive) as package:
            package.getinfo("Adby.app/Contents/MacOS/Adby")
            info = plistlib.loads(package.read("Adby.app/Contents/Info.plist"))
            if info.get("AdbyReleaseVersion") != version or info.get("CFBundleIdentifier") != "local.adby":
                raise ValueError("App identifier or version mismatch")

    # Never execute or copy Ruby code from the release.
    content = TEMPLATE.read_text().replace("@TOKEN@", token)
    content = content.replace("@VERSION@", version).replace("@SHA256@", digest)
    cask.parent.mkdir(exist_ok=True, parents=True)
    cask.write_text(content)
    return f"Prepared Adby {version}"


def fetch_releases():
    # Shared runner IPs often exhaust GitHub's anonymous API limit. Only
    # release metadata needs the authenticated CLI. Assets use public URLs.
    if os.getenv("GH_TOKEN"):
        return json.loads(subprocess.check_output(
            ["gh", "api", "--hostname", "github.com", RELEASES], timeout=45
        ))
    with urllib.request.urlopen("https://api.github.com/" + RELEASES, timeout=30) as response:
        return json.load(response)


if __name__ == "__main__":
    releases = fetch_releases()
    for dev, filename in [(False, "adby.rb"), (True, "adby@dev.rb")]:
        print(filename, sync(latest(releases, dev=dev), CASKS / filename, dev=dev))

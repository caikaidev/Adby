"""Update the local cask only from a verified public Adby stable release."""
import hashlib
import json
import plistlib
import re
import tempfile
import urllib.error
import urllib.request
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CASK = ROOT / "Casks/adby.rb"
TEMPLATE = ROOT / "scripts/adby.rb.in"
REPO = "caikaidev/Adby"
LATEST = f"https://api.github.com/repos/{REPO}/releases/latest"
VERSION = r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}"


def latest():
    try:
        with urllib.request.urlopen(LATEST, timeout=30) as response:
            return json.load(response)
    except urllib.error.HTTPError as exc:
        if exc.code == 404:
            return None
        raise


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


def sync(release, cask=CASK):
    if not release or release["draft"] or release["prerelease"] or not release["published_at"]:
        return "No published stable release"
    tag = release["tag_name"]
    if not re.fullmatch("v" + VERSION, tag):
        raise ValueError("Expected a stable vX.Y.Z tag")
    version = tag[1:]
    name = f"adby-{version}-macos-arm64.zip"
    if cask.exists():
        installed = cask.read_text()
        current = re.search(r'^  version "(' + VERSION + r')"$', installed, re.M)
        if not current:
            raise ValueError("Cannot determine current cask version")
        if current[1] == version:
            digest = next((a.get("digest") for a in release["assets"] if a["name"] == name), None)
            checksum = re.search(r'^  sha256 "([0-9a-f]{64})"$', installed, re.M)
            if not checksum or "sha256:" + checksum[1] != digest:
                raise ValueError("Existing version has changed or lost its ZIP")
            return "Already current"
        if tuple(map(int, current[1].split("."))) > tuple(map(int, version.split("."))):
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
            if info.get("CFBundleShortVersionString") != version or info.get("CFBundleIdentifier") != "local.adby":
                raise ValueError("App identifier or version mismatch")

    # Never execute or copy Ruby code from the release.
    content = TEMPLATE.read_text().replace("@VERSION@", version).replace("@SHA256@", digest)
    cask.parent.mkdir(exist_ok=True, parents=True)
    cask.write_text(content)
    return f"Prepared Adby {version}"


if __name__ == "__main__":
    print(sync(latest()))

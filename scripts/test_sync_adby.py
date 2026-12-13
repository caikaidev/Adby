import hashlib
import io
import plistlib
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

from sync_adby import fetch_releases, latest, sync


def fixture(version="2.0.0", *, app_version=None, checksum=None, arch="universal"):
    name = f"adby-{version}-macos-{arch}.zip"
    base = f"https://github.com/caikaidev/Adby/releases/download/v{version}/"
    archive = io.BytesIO()
    with zipfile.ZipFile(archive, "w") as package:
        package.writestr("Adby.app/Contents/MacOS/Adby", b"fixture")
        package.writestr("Adby.app/Contents/Info.plist", plistlib.dumps({
            "AdbyReleaseVersion": app_version or version,
            "CFBundleIdentifier": "local.adby",
        }))
    data = archive.getvalue()
    sha = checksum or hashlib.sha256(data).hexdigest()
    files = {base + name: data, base + name + ".sha256": f"{sha}  {name}\n".encode()}
    release = dict(tag_name=f"v{version}", published_at="2026-01-01", draft=False, prerelease=False,
                   assets=[dict(name=url.split("/")[-1], state="uploaded", browser_download_url=url,
                                digest="sha256:" + hashlib.sha256(blob).hexdigest())
                           for url, blob in files.items()])
    return release, files


class SyncTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.cask = Path(tmp.name) / "Casks/adby.rb"

    def run_sync(self, release, files, dev=False):
        with patch("urllib.request.urlopen", side_effect=lambda url, timeout: io.BytesIO(files[url])):
            return sync(release, self.cask, dev=dev)

    def test_metadata_uses_authenticated_api_on_actions(self):
        with patch.dict("os.environ", {"GH_TOKEN": "fixture"}), \
             patch("subprocess.check_output", return_value=b"[]") as call:
            self.assertEqual(fetch_releases(), [])
            self.assertEqual(call.call_args.args[0], [
                "gh", "api", "--hostname", "github.com",
                "repos/caikaidev/Adby/releases?per_page=100",
            ])

    def test_no_stable_release(self):
        release, _ = fixture()
        for value in [None, dict(release, draft=True), dict(release, prerelease=True),
                      dict(release, published_at=None)]:
            self.run_sync(value, {})
            self.assertFalse(self.cask.exists())

    def test_verified_install_repeat_and_numeric_upgrade(self):
        release, files = fixture("2.9.0")
        self.run_sync(release, files)
        text = self.cask.read_text()
        self.assertIn('version "2.9.0"', text)
        self.assertIn(release["assets"][0]["digest"].split(":")[1], text)
        self.assertEqual(self.run_sync(release, {}), "Already current")
        self.run_sync(*fixture("2.10.0"))
        self.run_sync(release, {})
        self.assertIn('version "2.10.0"', self.cask.read_text())

    def test_dev_is_separate_and_sorts_numerically(self):
        stable, _ = fixture("0.0.1")
        dev, files = fixture("0.0.1-dev.10")
        dev["prerelease"] = True
        items = [stable, dev, dict(dev, tag_name="v0.0.1-dev.9"),
                 dict(dev, tag_name="v0.0.1-dev.11", draft=True)]
        self.assertIs(latest(items, dev=False), stable)
        self.assertIs(latest(items, dev=True), dev)
        self.run_sync(dev, {})
        self.run_sync(stable, {}, dev=True)
        self.assertFalse(self.cask.exists())
        self.run_sync(dev, files, dev=True)
        self.assertIn('cask "adby@dev"', self.cask.read_text())
        self.assertIn('version "0.0.1-dev.10"', self.cask.read_text())

    def test_migrate_intel_support_without_replacing_old_arm_zip(self):
        old, files = fixture("0.0.1-dev.1", arch="arm64")
        old["prerelease"] = True
        # A single-architecture package cannot be offered as universal.
        with self.assertRaises(ValueError):
            self.run_sync(old, files, dev=True)
        self.cask.parent.mkdir(exist_ok=True)
        sha = old["assets"][0]["digest"].split(":")[1]
        self.cask.write_text(f'  version "0.0.1-dev.1"\n  sha256 "{sha}"\n  url "old-macos-arm64.zip"\n')
        self.assertEqual(self.run_sync(old, {}, dev=True), "Already current")
        new, files = fixture("0.0.1-dev.2")
        new["prerelease"] = True
        self.run_sync(new, files, dev=True)
        self.assertIn("macos-universal.zip", self.cask.read_text())
        self.assertNotIn("depends_on arch:", self.cask.read_text())

    def test_replaced_release(self):
        release, files = fixture()
        self.run_sync(release, files)
        before = self.cask.read_bytes()
        release["assets"][0]["digest"] = "sha256:" + "0" * 64
        with self.assertRaises(ValueError):
            self.run_sync(release, {})
        self.assertEqual(before, self.cask.read_bytes())

    def test_invalid_metadata_and_content(self):
        release, files = fixture()
        for invalid, blobs in [
            (dict(release, tag_name="v2.0.0-rc1"), {}),
            (dict(release, assets=[]), {}),
            (release, dict.fromkeys(files, b"invalid")),
            fixture(checksum="0" * 64),
            fixture(app_version="2.0.1"),
        ]:
            with self.assertRaises(ValueError):
                self.run_sync(invalid, blobs)
            self.assertFalse(self.cask.exists())

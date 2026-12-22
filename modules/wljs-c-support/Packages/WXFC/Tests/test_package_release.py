"""Offline packaging integration tests: python3 -m unittest discover -s Tests -p 'test_package_release.py'."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import unittest
from unittest.mock import patch
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import package_release as release


class PackageTests(unittest.TestCase):
    def test_version(self):
        self.assertEqual(release.read_version('"Version" \n -> "1.20.3"'), "1.20.3")
        for text in ('"Version" -> "dev"', '"Version" -> "1.2.3" "Version" -> "2.3.4"', ''):
            with self.assertRaises(ValueError):
                release.read_version(text)

    def test_package_all_targets_without_rebuilding_resources(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            repo = root / "repo"
            repo.mkdir()
            (repo / "PacletInfo.wl").write_text('"Version" -> "1.2.3"')
            expected_resources = {}
            entries = {}
            for system, target in release.TARGETS.items():
                windows = system.startswith("Windows")
                extension = ".dll" if windows else ".dylib" if system.startswith("MacOSX") else ".so"
                for folder in ([system + "-v8", system + "-v7"] if system.startswith("MacOSX") else [system]):
                    resources = repo / "LibraryResources" / folder
                    resources.mkdir(parents=True)
                    for name in ("llink" + extension, "llink_worker.exe" if windows else "llink_worker", "manifest.json"):
                        path = resources / name
                        payload = (folder + "/" + name).encode()
                        path.write_bytes(payload)
                        if name.startswith("llink_worker"):
                            path.chmod(0o755)
                        expected_resources[str(path.relative_to(repo))] = payload
                distribution = root / target / "zig-distribution"
                (distribution / "lib").mkdir(parents=True)
                (distribution / "lib" / "header.h").write_text("compiler headers")
                (distribution / "LICENSE").write_text("compiler license")
                executable = distribution / ("zig.exe" if windows else "zig")
                executable.write_bytes(target.encode())
                # Deliberately omit executable mode: the packager must restore it.
                archive = root / (target + (".zip" if windows else ".tar.xz"))
                if windows:
                    with zipfile.ZipFile(archive, "w") as output:
                        for path in distribution.rglob("*"):
                            output.write(path, str(path.relative_to(distribution.parent)))
                else:
                    with tarfile.open(archive, "w:xz") as output:
                        output.add(distribution, arcname=distribution.name)
                entries[target] = {"tarball": archive.as_uri(), "shasum": hashlib.sha256(archive.read_bytes()).hexdigest()}
            index = root / "index.json"
            index.write_text(json.dumps({release.ZIG_VERSION: entries}))
            for args in (("init", "-q"), ("add", "."),
                         ("-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false", "commit", "-qm", "fixture")):
                subprocess.run(["git", *args], cwd=repo, check=True)
            (repo / "untracked.zip").write_text("must not ship")
            (repo / "PacletInfo.wl").write_text('"Version" -> "9.9.9"')
            with patch.object(release, "ZIG_INDEX", index.as_uri()):
                archive = release.package(repo, root / "output", release.ZIG_VERSION)
            self.assertEqual(archive.name, "CWorker-1.2.3.zip")
            with zipfile.ZipFile(archive) as package:
                self.assertIsNone(package.testzip())
                self.assertNotIn("CWorker/untracked.zip", package.namelist())
                self.assertFalse(any("/.git/" in name for name in package.namelist()))
                self.assertEqual(package.read("CWorker/PacletInfo.wl"), b'"Version" -> "1.2.3"')
                for name, payload in expected_resources.items():
                    self.assertEqual(package.read("CWorker/" + name), payload)
                    if name.endswith("llink_worker"):
                        self.assertTrue(package.getinfo("CWorker/" + name).external_attr >> 16 & 0o111)
                for system, target in release.TARGETS.items():
                    prefix = "CWorker/CCompiler/" + system + "/"
                    executable = "zig.exe" if system.startswith("Windows") else "zig"
                    self.assertEqual(package.read(prefix + executable), target.encode())
                    self.assertEqual(package.read(prefix + "lib/header.h"), b"compiler headers")
                    self.assertEqual(package.read(prefix + "LICENSE"), b"compiler license")
                    if executable == "zig":
                        self.assertTrue(package.getinfo(prefix + executable).external_attr >> 16 & 0o111)

    def test_checksum_mismatch_stops_install(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            archive = root / "download.zip"
            archive.write_bytes(b"corrupt download")
            work = root / "work"
            work.mkdir()
            with self.assertRaisesRegex(ValueError, "SHA-256 mismatch"):
                release.install_zig({"tarball": archive.as_uri(), "shasum": "0" * 64}, root / "compiler", work)
            self.assertFalse((root / "compiler").exists())


if __name__ == "__main__":
    unittest.main()

#!/usr/bin/env python3
"""Package the committed repository and five Zig distributions; never compile resources.

Requires Python 3.12+ (tar extraction filters), Git, and HTTPS access to ziglang.org.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import tarfile
import tempfile
from urllib.request import urlopen
import zipfile

ROOT = Path(__file__).resolve().parent.parent
ZIG_VERSION = "0.17.1"
ZIG_INDEX = "https://ziglang.org/download/index.json"
TARGETS = {
    "MacOSX-ARM64": "aarch64-macos",
    "MacOSX-x86-64": "x86_64-macos",
    "Linux-ARM64": "aarch64-linux",
    "Linux-x86-64": "x86_64-linux",
    "Windows-x86-64": "x86_64-windows",
}


def read_version(text):
    matches = re.findall(r'"Version"\s*->\s*"(\d+\.\d+\.\d+)"', text)
    if len(matches) != 1:
        raise ValueError("PacletInfo.wl must contain one numeric major.minor.patch Version")
    return matches[0]


def committed_version(root):
    return read_version(subprocess.check_output(
        ["git", "show", "HEAD:PacletInfo.wl"], cwd=root, text=True))


def install_zig(entry, destination, work):
    archive = work / ("zig.zip" if entry["tarball"].endswith(".zip") else "zig.tar.xz")
    with urlopen(entry["tarball"], timeout=120) as response, archive.open("wb") as output:
        shutil.copyfileobj(response, output)
    with archive.open("rb") as source:
        digest = hashlib.file_digest(source, "sha256").hexdigest()
    if digest != entry["shasum"]:
        raise ValueError(f"SHA-256 mismatch for {entry['tarball']}")
    unpacked = work / "unpacked"
    unpacked.mkdir()
    if zipfile.is_zipfile(archive):
        with zipfile.ZipFile(archive) as source:
            source.extractall(unpacked)
    else:
        with tarfile.open(archive) as source:
            source.extractall(unpacked, filter="data")
    roots = list(unpacked.iterdir())
    if len(roots) != 1 or not roots[0].is_dir():
        raise ValueError("Expected a single root directory in the Zig distribution")
    shutil.move(str(roots[0]), destination)
    executable = destination / ("zig.exe" if destination.name.startswith("Windows") else "zig")
    if not executable.is_file() or not (destination / "lib").is_dir():
        raise ValueError(f"Incomplete Zig distribution: {destination.name}")
    if executable.name == "zig":
        executable.chmod(executable.stat().st_mode | 0o111)


def package(root, output_directory, zig_version):
    version = committed_version(root)
    with urlopen(ZIG_INDEX, timeout=120) as response:
        release = json.load(response)[zig_version]
    # Check all five targets before downloading anything.
    entries = {system: release[target] for system, target in TARGETS.items()}
    output_directory.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="cworker-release-") as temporary:
        work = Path(temporary)
        package_root = work / "CWorker"
        package_root.mkdir()
        snapshot = work / "source.tar"
        subprocess.run(["git", "archive", "--format=tar", "-o", str(snapshot), "HEAD"],
                       cwd=root, check=True)
        with tarfile.open(snapshot) as source:
            source.extractall(package_root, filter="data")
        compiler_root = package_root / "CCompiler"
        compiler_root.mkdir()
        for system, entry in entries.items():
            extension = ".dll" if system.startswith("Windows") else ".dylib" if system.startswith("MacOSX") else ".so"
            worker = "llink_worker.exe" if system.startswith("Windows") else "llink_worker"
            for folder in ([system + "-v8", system + "-v7"] if system.startswith("MacOSX") else [system]):
                resources = package_root / "LibraryResources" / folder
                for name in ("llink" + extension, worker, "manifest.json"):
                    if not (resources / name).is_file():
                        raise ValueError(f"Missing committed resource: {folder}/{name}")
            print(f"Downloading Zig {zig_version} for {system}", flush=True)
            with tempfile.TemporaryDirectory(dir=work) as download:
                install_zig(entry, compiler_root / system, Path(download))
        archive = shutil.make_archive(str(output_directory / f"CWorker-{version}"),
                                      "zip", work, "CWorker")
    return Path(archive)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--zig-version", default=ZIG_VERSION)
    parser.add_argument("--output", type=Path, default=ROOT / "dist")
    parser.add_argument("--print-version", action="store_true")
    args = parser.parse_args()
    if args.print_version:
        print(committed_version(ROOT))
    else:
        print(package(ROOT, args.output.resolve(), args.zig_version))


if __name__ == "__main__":
    main()

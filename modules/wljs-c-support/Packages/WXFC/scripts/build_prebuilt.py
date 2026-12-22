#!/usr/bin/env python3
"""Build release hosts + example workers; Zig cross-compiles Linux and Windows.
No Wolfram SDK headers are copied into the distribution.
"""
import argparse
import hashlib
import json
from pathlib import Path
import platform
import re
import subprocess

ROOT = Path(__file__).resolve().parent.parent
NATIVE = ROOT / "Native"
TARGETS = {
    "Linux-x86-64": "x86_64-linux-gnu.2.34",
    "Linux-ARM64": "aarch64-linux-gnu.2.34",
    "Windows-x86-64": "x86_64-windows-gnu",
    "MacOSX-ARM64": "arm64",
    "MacOSX-x86-64": "x86_64",
}

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--include", required=True, type=Path, help="Installed Wolfram C headers")
    parser.add_argument("--systems", nargs="+", choices=TARGETS, default=list(TARGETS))
    parser.add_argument("--zig", default="zig")
    args = parser.parse_args()
    if not (args.include / "WolframLibrary.h").is_file():
        parser.error("--include must contain WolframLibrary.h")
    if any(system.startswith("MacOSX") for system in args.systems):
        header = (args.include / "WolframLibrary.h").read_text()
        if not re.search(r"^#define\s+WolframLibraryVersion\s+8\b", header, re.MULTILINE):
            parser.error("macOS v8 builds require LibraryLink v8 headers")
    for system in args.systems:
        windows = system.startswith("Windows")
        mac = system.startswith("MacOSX")
        out = ROOT / "LibraryResources" / (system + "-v8" if mac else system)
        out.mkdir(parents=True, exist_ok=True)
        if mac:
            if platform.system() != "Darwin":
                parser.error("macOS builds require macOS and its SDK; select --systems for cross targets")
            cc = ["xcrun", "clang", "-arch", TARGETS[system], "-mmacosx-version-min=11.0"]
            flags = ["-dynamiclib", "-pthread"]
        else:
            cc = [args.zig, "cc", "-target", TARGETS[system]]
            flags = ["-shared"] if windows else ["-shared", "-fPIC", "-pthread"]
        extension = ".dll" if windows else ".dylib" if mac else ".so"
        host = out / ("llink" + extension)
        worker = out / ("llink_worker" + (".exe" if windows else ""))
        common = ["-O3", "-std=c11", "-D_POSIX_C_SOURCE=200809L", "-Wall", "-Wextra", "-Wpedantic"]
        if not mac:
            common += ["-s"]
        commands = [
            cc + common + flags + ["-isystem", str(args.include), str(NATIVE / "llink.c"), "-o", str(host)],
            cc + common + [str(NATIVE / "llink_worker.c"), str(NATIVE / "wxfc.c"), "-o", str(worker)],
        ]
        for command in commands:
            print("Building", system, Path(command[-1]).name, flush=True)
            subprocess.run(command, check=True)
        for artifact in (host.with_suffix(".pdb"), host.with_suffix(".lib"), worker.with_suffix(".pdb")):
            artifact.unlink(missing_ok=True)
        sources = [NATIVE / "llink.c", NATIVE / "llink_worker.c", NATIVE / "wxfc.c"] + sorted(NATIVE.glob("*.h"))
        manifest = {
            "system_id": system, "abi": 1,
            "compiler": subprocess.check_output(cc[:2] + ["--version"], text=True).splitlines()[0],
            "zero_copy": not windows,
            "runtime": "Windows 10+ (Universal C Runtime)" if windows else "macOS 11+" if mac else "Linux 5.3+, glibc 2.34+, procfs",
            "sources_sha256": {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in sources},
            "binaries_sha256": {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in (host, worker)},
            "validation": "Build only; see README for runtime test coverage.",
        }
        (out / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")

if __name__ == "__main__":
    main()

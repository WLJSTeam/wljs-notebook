#!/usr/bin/env python3
"""Build LibraryLink hosts and Python bridges; Zig cross-compiles Linux and Windows.
No Wolfram SDK headers are copied into the distribution.
"""
import argparse
import hashlib
import json
from pathlib import Path
import platform
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent.parent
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
    args.include = args.include.resolve()
    for system in args.systems:
        out = ROOT / "LibraryResources" / system
        out.mkdir(parents=True, exist_ok=True)
        windows = system.startswith("Windows")
        mac = system.startswith("MacOSX")
        if mac:
            if platform.system() != "Darwin":
                parser.error("macOS builds require macOS and its SDK; select --systems for cross targets")
            cc = ["xcrun", "clang", "-arch", TARGETS[system], "-mmacosx-version-min=11.0"]
            flags = ["-dynamiclib", "-pthread"]
        else:
            cc = [args.zig, "cc", "-target", TARGETS[system]]
            flags = ["-shared"] if windows else ["-shared", "-fPIC", "-pthread"]
        extension = ".dll" if windows else ".dylib" if mac else ".so"
        host = out / ("pyllink" + extension)
        worker = out / ("bridge" + extension)
        common = ["-O3", "-std=c11", "-D_POSIX_C_SOURCE=200809L", "-Wall", "-Wextra", "-Wpedantic"]
        if not mac:
            common += ["-s"]
        commands = [
            cc + common + flags + ["-isystem", str(args.include), str(ROOT / "Native/llink.c"), "-o", str(host)],
            cc + common + flags + [str(ROOT / "Native/bridge.c"), "-o", str(worker)],
        ]
        for command in commands:
            print("Building", system, Path(command[-1]).name, flush=True)
            with tempfile.TemporaryDirectory() as work:
                subprocess.run(command, check=True, cwd=work)
        for artifact in (host.with_suffix(".pdb"), host.with_suffix(".lib"), worker.with_suffix(".pdb"), worker.with_suffix(".lib"), out / "llink.lib"):
            artifact.unlink(missing_ok=True)
        sources = [ROOT / "Native/llink.c", ROOT / "Native/bridge.c"] + sorted(ROOT.glob("Native/*.h"))
        manifest = {
            "system_id": system, "abi": 3,
            "compiler": subprocess.check_output(cc[:2] + ["--version"], text=True, cwd=out).splitlines()[0],
            "zero_copy": not windows,
            "runtime": "Windows 10+ (Universal C Runtime)" if windows else "macOS 11+" if mac else "Linux 5.3+, glibc 2.34+, procfs",
            "sources_sha256": {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in sources},
            "binaries_sha256": {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in (host, worker)},
            "validation": "Build only; see README for runtime test coverage.",
        }
        (out / "a.o").unlink(missing_ok=True)
        (out / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")

if __name__ == "__main__":
    main()

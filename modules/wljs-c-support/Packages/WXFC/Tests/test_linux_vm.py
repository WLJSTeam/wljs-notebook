#!/usr/bin/env python3
"""Run real Linux backend integration in a disposable QEMU initramfs.
Requires qemu-system-x86_64, Zig, a Linux x86_64 kernel and extracted glibc >=2.34.
Does not contain or simulate a Wolfram kernel.
"""
import argparse
import gzip
from pathlib import Path
import stat
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent.parent

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--include", required=True, type=Path)
    p.add_argument("--kernel", required=True, type=Path)
    p.add_argument("--libc", required=True, type=Path, help="directory containing libc.so.6 and ld-linux-x86-64.so.2")
    args = p.parse_args()
    with tempfile.TemporaryDirectory(prefix="wxfc-linux-") as temporary:
        temp = Path(temporary)
        subprocess.run(["zig", "cc", "-target", "x86_64-linux-gnu.2.34", "-O3", "-g", "-std=c11",
                        "-isystem", str(args.include), "-I", str(ROOT / "Native"), str(ROOT / "Tests" / "test_llink_native.c"),
                        "-pthread", "-o", str(temp / "init")], check=True)
        archive = bytearray()
        inode = 0
        def add(name, data=b"", mode=stat.S_IFREG | 0o755, major=0, minor=0):
            nonlocal inode
            inode += 1
            name = name.encode() + b"\0"
            fields = [inode, mode, 0, 0, 1, 0, len(data), 0, 0, major, minor, len(name), 0]
            archive.extend(b"070701" + "".join(f"{x:08x}" for x in fields).encode() + name)
            archive.extend(b"\0" * (-len(archive) % 4))
            archive.extend(data)
            archive.extend(b"\0" * (-len(archive) % 4))
        for directory in ("lib", "lib64", "proc", "dev"):
            add(directory, mode=stat.S_IFDIR | 0o755)
        add("dev/console", mode=stat.S_IFCHR | 0o600, major=5, minor=1)
        add("dev/null", mode=stat.S_IFCHR | 0o666, major=1, minor=3)
        add("init", (temp / "init").read_bytes())
        add("llink_worker", (ROOT / "LibraryResources/Linux-x86-64/llink_worker").read_bytes())
        for library in ("libc.so.6", "libm.so.6"):
            add("lib/" + library, (args.libc / library).read_bytes())
        add("lib64/ld-linux-x86-64.so.2", (args.libc / "ld-linux-x86-64.so.2").read_bytes())
        add("TRAILER!!!", mode=0)
        initramfs = temp / "initramfs.gz"
        initramfs.write_bytes(gzip.compress(archive))
        result = subprocess.run(["qemu-system-x86_64", "-machine", "q35,accel=tcg", "-m", "256", "-smp", "2",
                                 "-nographic", "-no-reboot", "-kernel", str(args.kernel), "-initrd", str(initramfs),
                                 "-append", "console=ttyS0 quiet panic=1"], capture_output=True, text=True, timeout=90)
        print(result.stdout)
        if result.stderr:
            print(result.stderr)
        if result.returncode or "PASS native host integration" not in result.stdout:
            raise SystemExit("Linux backend integration failed")

if __name__ == "__main__":
    main()

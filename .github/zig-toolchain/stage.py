"""Stage the pinned upstream Zig distribution for one WLJS installer (Python 3.12+)."""
import argparse
import json
from pathlib import Path
import sys
import tempfile
from urllib.request import urlopen

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[1] / "modules/wljs-c-support/Packages/WXFC/scripts"))
from package_release import TARGETS, ZIG_INDEX, ZIG_VERSION, install_zig


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--version", action="version", version=ZIG_VERSION)
    parser.add_argument("system", choices=TARGETS)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    checksums = json.loads((HERE / f"{ZIG_VERSION}.json").read_text())
    with urlopen(ZIG_INDEX, timeout=120) as response:
        entry = json.load(response)[ZIG_VERSION][TARGETS[args.system]]
    if entry["shasum"] != checksums[args.system]:
        raise ValueError(f"Zig index disagrees with pinned checksum for {args.system}")
    args.output.mkdir(parents=True, exist_ok=True)
    destination = args.output.resolve() / args.system
    if destination.exists():
        parser.error(f"staging directory already exists: {destination}")
    with tempfile.TemporaryDirectory(dir=args.output) as work:
        staging = Path(work)
        install_zig(entry, staging / args.system, staging)
        (staging / args.system).rename(destination)


if __name__ == "__main__":
    main()

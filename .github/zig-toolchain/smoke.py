"""Compile, link and execute a C11 program with the compiler at its installed path."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile

system, version = sys.argv[1:]
if system.startswith("Windows"):
    zig = Path(os.environ["LOCALAPPDATA"]) / "Programs/WLJS/Zig/zig.exe"
elif system.startswith("MacOSX"):
    zig = Path("/Applications") / f"WLJS Zig ({system})" / "zig"
else:
    zig = Path("/opt/wljs/zig") / system / "zig"

if subprocess.check_output([zig, "version"], text=True).strip() != version:
    sys.exit(f"Unexpected Zig version at {zig}")
with tempfile.TemporaryDirectory() as tmp:
    source = Path(tmp) / "smoke.c"
    source.write_text('#include <stdio.h>\n_Static_assert(__STDC_VERSION__ >= 201112L, "C11 required");\n'
                      'int main(void) { return puts("wljs_c11_ready") < 0; }\n')
    program = Path(tmp) / ("smoke.exe" if os.name == "nt" else "smoke")
    subprocess.run([zig, "cc", "-std=c11", source, "-o", program], cwd=tmp, check=True)
    if subprocess.check_output([program], text=True).strip() != "wljs_c11_ready":
        sys.exit("Unexpected C11 program output")

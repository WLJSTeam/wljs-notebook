"""Select a usable interpreter before opening the native worker connection."""
import hashlib
import importlib.util
import json
from pathlib import Path
import re
import site
import subprocess
import sys
import tempfile


def select(cache, packages, install):
    # The user supplies import name -> pip distribution, never shell fragments.
    for name, dist in packages.items():
        if not name.isidentifier() or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*", dist):
            raise ValueError("Invalid module or distribution name")
    missing = {n: d for n, d in packages.items() if importlib.util.find_spec(n) is None}
    if not missing:
        return sys.executable
    if not install:
        raise RuntimeError("Missing modules: " + ", ".join(missing))
    key = json.dumps([sys.executable, sys.version, packages], sort_keys=True)
    root = Path(cache) / hashlib.sha256(key.encode()).hexdigest()[:24]
    relative = "Scripts/python.exe" if sys.platform == "win32" else "bin/python"
    marker = root / "ready"
    if marker.exists():
        candidate = root / marker.read_text().strip() / relative
        probe = "import importlib.util,sys; sys.exit(any(importlib.util.find_spec(n) is None for n in sys.argv[1:]))"
        if candidate.is_file() and subprocess.run(
                [str(candidate), "-E", "-c", probe, *packages], stdout=sys.stderr).returncode == 0:
            return str(candidate)
    root.mkdir(parents=True, exist_ok=True)
    # Independent builds avoid exposing partial installs to simultaneous kernels.
    import shutil
    import venv
    env = Path(tempfile.mkdtemp(dir=root))
    try:
        venv.EnvBuilder(with_pip=True, system_site_packages=True).create(env)
        python = str(env / relative)
        if sys.prefix != sys.base_prefix:
            # A venv created from another venv inherits only the base interpreter.
            # Keep the selected environment's imports available as well.
            locations = [d for d in site.getsitepackages() if Path(d).is_dir()]
            dest = next(env.glob("lib/python*/site-packages")) if sys.platform != "win32" else env / "Lib/site-packages"
            (dest / "pyworker_base.pth").write_text("\n".join(locations) + "\n")
        subprocess.run([python, "-E", "-m", "pip", "install", "--disable-pip-version-check",
                        "--no-input", "--retries", "1", "--timeout", "15", *missing.values()],
                       check=True, stdout=sys.stderr)
        subprocess.run([python, "-E", "-c",
                        "import importlib,sys; [importlib.import_module(n) for n in sys.argv[1:]]",
                        *packages], check=True)
        pending = env / "ready"
        pending.write_text(env.name)
        pending.replace(marker)
        return python
    except BaseException:
        shutil.rmtree(env, ignore_errors=True)
        raise


if __name__ == "__main__":
    cache, requested, auto = sys.argv[1:]
    packages = json.loads(requested)
    try:
        result = {"Python": select(cache, packages, auto == "1")}
    except Exception as exc:
        result = {"Error": str(exc)}
    print(json.dumps(result))

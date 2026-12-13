"""Exercise startup installation with a local wheel and no package index."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Python"))
from setup_worker import select


class SetupTests(unittest.TestCase):
    def test_private_install_and_reuse(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            wheel = root / "wxftest_demo-1.0-py3-none-any.whl"
            info = "wxftest_demo-1.0.dist-info/"
            with zipfile.ZipFile(wheel, "w") as archive:
                archive.writestr("wxftest_module.py", "answer = 42\n")
                archive.writestr(info+"METADATA", "Metadata-Version: 2.1\nName: wxftest-demo\nVersion: 1.0\n")
                archive.writestr(info+"WHEEL", "Wheel-Version: 1.0\nRoot-Is-Purelib: true\nTag: py3-none-any\n")
                archive.writestr(info+"RECORD", "wxftest_module.py,,\n")
            packages = {"wxftest_module": "wxftest-demo"}
            with patch.dict(os.environ, PIP_NO_INDEX="1", PIP_FIND_LINKS=root.as_uri()):
                python = select(root, packages, True)
                self.assertIn(root, Path(python).parents)
                subprocess.run([python, "-E", "-c",
                                "import wxftest_module; assert wxftest_module.answer == 42"], check=True)
                wheel.unlink()
                self.assertEqual(select(root, packages, True), python)
                with self.assertRaises(RuntimeError):
                    select(root, packages, False)

    def test_invalid_package(self):
        with self.assertRaises(ValueError):
            select(".", {"missing": "--invalid"}, True)

"""Run with python3 -m unittest discover -s Tests (with or without NumPy)."""
from pathlib import Path
import importlib.util
import struct
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Python"))
import wxf
from interpreter import execute, interpretate
from worker import respond


class WorkerTests(unittest.TestCase):
    def round_trip(self, obj):
        data = bytearray(4096)
        n = wxf.Writer(data).write(obj)
        return interpretate(wxf.Reader(data[:n]).read())

    def test_scalars(self):
        values = [True, False, None, -(2**63), 2**100, 1.25, 2+3j, "π☃", b"a\0b"]
        self.assertEqual(self.round_trip({"nested": values}), {"nested": values})
        for token, fmt in zip(b"CjiL", "bhiq"):
            encoded = b"8:" + bytes([token]) + struct.pack("<"+fmt, -17)
            self.assertEqual(wxf.Reader(encoded).read(), -17)

    def test_reject_bad_inputs(self):
        for data in (b"8:", b"8:S\x05x", b"8:\xc1\x03\x01\x05", b"8:C\x01x",
                     b"8:A\x01x", b"8:f" + b"\xff"*12):
            with self.assertRaises((ValueError, IndexError, struct.error)):
                wxf.Reader(data).read()

    def test_fallback_views(self):
        with patch.object(wxf, "np", None):
            for code, (dtype, _) in wxf.TYPES.items():
                payload = bytearray(b"8:\xc2" + bytes([code, 2, 3, 4]) + bytes(12 * int(dtype[1:])))
                reader = wxf.Reader(payload)
                view = reader.read()
                self.assertTrue(view.readonly)
                self.assertEqual(view.shape[:2], (3, 4))
                output = bytearray(len(payload))
                self.assertEqual(wxf.Writer(output, reader.views).write(view), len(payload))
                self.assertEqual(output, payload)

    def test_worker_errors_and_recovery(self):
        target = bytearray(128)
        n = respond(b"broken", target)
        self.assertEqual(wxf.Reader(target[:n]).read()[0], "error")
        source = bytearray(100)
        n = wxf.Writer(source).write(["exec", "x=9; x+3", None])
        size = respond(source[:n], target)
        self.assertEqual(wxf.Reader(target[:size]).read(), ["ok", 12])

    def test_execution(self):
        self.assertEqual(execute("print('π'); 2*3", None), {"Output":"π\n", "Result":6})
        self.assertEqual(self.round_trip(object()), "[object]")

    def test_display_without_ipython(self):
        source = """
class Example:
    def _repr_mimebundle_(self, include=None, exclude=None):
        return {"text/plain": "fallback", "text/markdown": "**rich**"}, {}
print("before")
display(Example())
display({"image/jpeg": "/9j/"}, raw=True)
print("after")
42
"""
        with patch.dict(sys.modules, {"IPython": None}):
            records, text, value = execute(source, None, "Display")
        self.assertEqual(records, [["text/plain", "before\n"], ["text/markdown", "**rich**"],
                                   ["image/jpeg", b"\xff\xd8\xff"], ["text/plain", "after\n"]])
        self.assertEqual((text, value), ("", 42))

    def test_notebook_print_and_stderr(self):
        source = """
import io, logging, sys
cell_log = logging.StreamHandler()
print("one", "two", sep="/", end="")
print("three\\nfour", flush=True)
print("warning", file=sys.stderr)
private = io.StringIO()
print("private", file=private)
print()
private.getvalue()
"""
        with patch.object(sys, "stderr", None):
            records, text, value = execute(source, None, "Display")
            self.assertEqual(records, [["text/plain", "one/two"], ["text/plain", "three\nfour\n"],
                                       ["text/plain", "warning\n"], ["text/plain", "\n"]])
            self.assertEqual((text, value), ("", "private\n"))
            # A handler created in a previous cell must write into this cell.
            self.assertEqual(execute("cell_log.stream.write('next'); cell_log.flush()", None, "Display"),
                             [[], "next", None])
            self.assertIsNone(sys.stderr)

    def test_display_before_error(self):
        source, target = bytearray(256), bytearray(8192)
        code = "display({'text/html':'<b>ok</b>'}, raw=True); print('end'); raise ValueError('bad')"
        size = wxf.Writer(source).write(["exec", code, None, "Display"])
        length = respond(source[:size], target)
        status, message, records = wxf.Reader(target[:length]).read()
        self.assertEqual(status, "error")
        self.assertIn("ValueError: bad", message)
        self.assertEqual(records, [["text/html", "<b>ok</b>"], ["text/plain", "end\n"]])
        self.assertEqual(execute("21 * 2", None, "Display"), [[], "", 42])

    @unittest.skipUnless(importlib.util.find_spec("IPython"), "IPython unavailable")
    def test_imported_display_across_cells(self):
        from IPython.display import display as original
        execute("from IPython.display import Markdown, display as show", None, "Display")
        self.assertEqual(execute("show(Markdown('**hi**'))", None, "Display"),
                         [[["text/markdown", "**hi**"]], "", None])
        from IPython.display import display
        self.assertIs(display, original)

    @unittest.skipUnless(importlib.util.find_spec("matplotlib"), "Matplotlib unavailable")
    def test_display_matplotlib_figure(self):
        source = """
from matplotlib.figure import Figure
fig = Figure(figsize=(1, 1))
fig.subplots().plot([1, 2])
display(fig)
"""
        with patch.dict(sys.modules, {"IPython": None}):
            records, text, value = execute(source, None, "Display")
        # Matplotlib can emit dependency warnings to stderr during import.
        self.assertTrue(all(mime == "text/plain" for mime, _ in records[:-1]))
        mime, png = records[-1]
        self.assertEqual(mime, "image/png")
        self.assertTrue(png.startswith(b"\x89PNG\r\n\x1a\n"))
        self.assertEqual((text, value), ("", None))

    @unittest.skipIf(wxf.np is None, "NumPy unavailable")
    def test_endian_strides_and_ownership(self):
        np = wxf.np
        for dtype in wxf.CODES:
            arr = np.arange(12).astype(">" + dtype).reshape(3,4)[:, ::-1]
            received = self.round_trip(arr)
            np.testing.assert_array_equal(arr, received)
            self.assertFalse(received.flags.writeable)
            self.assertFalse(received.flags.owndata)


if __name__ == "__main__":
    unittest.main()

"""Run with python3 -m unittest discover -s Tests (with or without NumPy)."""
from pathlib import Path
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

"""Small, uncompressed WXF codec for worker requests and data-only replies."""
import math
import struct
from array import array
from typing import NamedTuple

try:
    import numpy as np
except ImportError:
    np = None


class Symbol(NamedTuple):
    name: str


class Call(NamedTuple):
    head: object
    args: list


class Association(NamedTuple):
    pairs: list


if np is not None:
    class NumericArray(np.ndarray):
        """Keep NumericArray semantics through views and elementwise operations."""


# WXF code -> (little-endian NumPy dtype, native memoryview format).
TYPES = {
    0: ("i1", "b"), 1: ("i2", "h"), 2: ("i4", "i"), 3: ("i8", "q"),
    16: ("u1", "B"), 17: ("u2", "H"), 18: ("u4", "I"), 19: ("u8", "Q"),
    34: ("f4", "f"), 35: ("f8", "d"), 51: ("c8", "f"), 52: ("c16", "d"),
}
CODES = {dtype: code for code, (dtype, _) in TYPES.items()}
SCALARS = {ord(k): struct.Struct("<" + v) for k, v in zip("CjiLr", "bhiqd")}


class Reader:
    def __init__(self, data):
        self.data = memoryview(data).cast("B").toreadonly()
        self.pos = 0
        self.views = {}

    def take(self, size):
        end = self.pos + size
        if end > len(self.data):
            raise ValueError("Truncated WXF payload")
        result = self.data[self.pos:end]
        self.pos = end
        return result

    def byte(self):
        value = self.data[self.pos]
        self.pos += 1
        return value

    def length(self):
        value = 0
        for shift in range(0, 63, 7):
            part = self.byte()
            value |= (part & 127) << shift
            if part < 128:
                return value
        raise ValueError("Invalid WXF length")

    def read(self):
        if self.take(2) != b"8:":
            raise ValueError("Expected uncompressed WXF 8")
        value = self.value()
        if self.pos != len(self.data):
            raise ValueError("Trailing WXF bytes")
        return value

    def value(self):
        token = self.byte()
        if token in SCALARS:
            fmt = SCALARS[token]
            result = fmt.unpack_from(self.data, self.pos)[0]
            self.pos += fmt.size
            return result
        if token in (193, 194):
            return self.array(token)
        if token == 102:  # function
            count = self.length()
            head = self.value()
            args = [self.value() for _ in range(count)]
            return args if head == Symbol("List") else Call(head, args)
        if token == 65:  # association
            pairs = []
            for _ in range(self.length()):
                if self.byte() not in (45, 58):
                    raise ValueError("Expected association rule")
                pairs.append((self.value(), self.value()))
            return Association(pairs)
        if token in b"sSBIR":
            raw = bytes(self.take(self.length()))
            if token == 66:
                return raw
            text = raw.decode("utf-8")
            if token == 115:
                return {"True": True, "False": False, "Null": None}.get(text, Symbol(text))
            if token == 73:
                return int(text)
            if token == 82:
                mantissa, _, exponent = text.partition("*^")
                return float(mantissa.split("`")[0] + "e" + (exponent or "0"))
            return text
        raise ValueError(f"Unknown WXF token {token}")

    def array(self, token):
        code = self.byte()
        dtype, fmt = TYPES[code]
        rank = self.length()
        if not 1 <= rank <= 64:
            raise ValueError("Invalid array rank")
        shape = tuple(self.length() for _ in range(rank))
        data = self.take(math.prod(shape) * int(dtype[1:]))
        if np is not None:
            result = np.frombuffer(data, dtype="<" + dtype).reshape(shape)
            return result.view(NumericArray) if token == 194 else result
        # memoryview lacks native complex indexing. Expose component pairs.
        dims = shape + (2,) if dtype.startswith("c") else shape
        result = data.cast(fmt, dims) if data else data.cast(fmt)
        self.views[id(result)] = (result, token, code, shape)
        return result


class Writer:
    def __init__(self, target, views=None):
        self.target = memoryview(target).cast("B")
        self.views = {} if views is None else views

    def put(self, data):
        end = self.pos + len(data)
        if end > len(self.target):
            raise BufferError("Result exceeds BufferSize")
        self.target[self.pos:end] = data
        self.pos = end

    def length(self, value):
        while value >= 128:
            self.put(bytes([(value & 127) | 128]))
            value >>= 7
        self.put(bytes([value]))

    def write(self, obj):
        self.pos = 0
        self.put(b"8:")
        self.value(obj)
        return self.pos

    def blob(self, tag, data):
        self.put(tag)
        self.length(len(data))
        self.put(data)

    def value(self, obj):
        if obj is None:
            self.put(b"s\x04Null")
        elif isinstance(obj, bool):
            self.put(b"s\x04True" if obj else b"s\x05False")
        elif isinstance(obj, int):
            if -(1 << 63) <= obj < 1 << 63:
                self.put(struct.pack("<cq", b"L", obj))
            else:
                self.blob(b"I", str(obj).encode())
        elif isinstance(obj, float):
            self.put(struct.pack("<cd", b"r", obj))
        elif isinstance(obj, complex):
            self.put(b"f\x02s\x07Complex")
            self.value(obj.real)
            self.value(obj.imag)
        elif isinstance(obj, str):
            self.blob(b"S", obj.encode("utf-8", "replace"))
        elif isinstance(obj, (bytes, bytearray)):
            self.blob(b"B", obj)
        elif isinstance(obj, dict):
            self.put(b"A")
            self.length(len(obj))
            for key, value in obj.items():
                self.put(b"-")
                self.value(key)
                self.value(value)
        elif isinstance(obj, (Symbol, Call, Association)):
            self.value("[object]")
        elif isinstance(obj, (list, tuple)):
            self.put(b"f")
            self.length(len(obj))
            self.put(b"s\x04List")
            for item in obj:
                self.value(item)
        elif np is not None and isinstance(obj, np.generic):
            scalar = obj.item()
            self.value("[object]" if isinstance(scalar, np.generic) else scalar)
        elif np is not None and isinstance(obj, np.ndarray):
            if not obj.ndim:
                return self.value(obj[()])
            code = CODES.get(obj.dtype.str[1:])
            if code is None:
                return self.value(obj.tolist() if obj.dtype.kind == "b" else "[object]")
            token = 194 if isinstance(obj, NumericArray) or obj.dtype.kind == "u" else 193
            contiguous = np.ascontiguousarray(obj, dtype=obj.dtype.newbyteorder("<"))
            self.array(token, code, obj.shape, memoryview(contiguous))
        elif isinstance(obj, (array, memoryview)):
            if id(obj) in self.views:
                _, token, code, shape = self.views[id(obj)]
                return self.array(token, code, shape, obj)
            view = memoryview(obj)
            fmt = view.format.lstrip("@=")
            kind = "i" if fmt in "bhilq" else "u" if fmt in "BHILQ" else "f" if fmt in "fd" else ""
            code = CODES.get(kind + str(view.itemsize))
            if code is None or not view.ndim:
                return self.value("[object]")
            self.array(194 if kind == "u" else 193, code, view.shape, view)
        else:
            self.value("[object]")

    def array(self, token, code, shape, view):
        if not view.nbytes:
            return self.value([])
        self.put(bytes([token, code]))
        self.length(len(shape))
        for dim in shape:
            self.length(dim)
        self.put(view.cast("B") if view.c_contiguous else view.tobytes())


class EventWriter(Writer):
    """Grow a private buffer per event, up to the worker's BufferSize."""
    def __init__(self, capacity, views=None):
        self.capacity = capacity
        self.target = bytearray()
        self.views = {} if views is None else views

    def put(self, data):
        end = self.pos + len(data)
        if end > self.capacity:
            raise BufferError("Event exceeds BufferSize")
        self.target[self.pos:end] = data
        self.pos = end

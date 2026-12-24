"""Remove Inno Setup's space padding from the unsigned installer's signing metadata."""
from pathlib import Path
import struct
import sys

import pefile


def prepare_installer(path, version):
    expected = {
        b"ProductName": "WLJS Zig C toolchain",
        b"ProductVersion": f"{version}.0",
        b"FileVersion": f"{version}.0",
    }
    image = bytearray(path.read_bytes())
    with pefile.PE(data=bytes(image), fast_load=True) as pe:
        certificates = pe.OPTIONAL_HEADER.DATA_DIRECTORY[pefile.DIRECTORY_ENTRY["IMAGE_DIRECTORY_ENTRY_SECURITY"]]
        if certificates.Size:
            raise ValueError("Expected an unsigned installer")
        pe.parse_data_directories(directories=[pefile.DIRECTORY_ENTRY["IMAGE_DIRECTORY_ENTRY_RESOURCE"]])
        tables = [table for group in pe.FileInfo for block in group for table in getattr(block, "StringTable", [])]
        if not tables:
            raise ValueError("Installer has no version string table")
        for table in tables:
            for field, text in expected.items():
                actual = table.entries[field].decode("utf-8")
                if actual.rstrip(" ") != text:
                    raise ValueError(f"Unexpected {field.decode()} in installer: {actual!r}")
                key_offset, value_offset = table.entries_offsets[field]
                original = (actual + "\0").encode("utf-16le")
                value = (text + "\0").encode("utf-16le")
                end = value_offset + len(original)
                if image[value_offset:end] != original:
                    raise ValueError(f"Invalid string resource for {field.decode()}")
                # Each UTF-16 key follows three WORDs: wLength, wValueLength, wType.
                # Keep the block size and every following file offset intact.
                struct.pack_into("<H", image, key_offset - 4, len(value) // 2)
                image[value_offset:end] = value.ljust(len(original), b"\0")

    output = path.with_suffix(".tmp")
    output.write_bytes(image)
    output.replace(path)


if __name__ == "__main__":
    prepare_installer(Path(sys.argv[1]), sys.argv[2])

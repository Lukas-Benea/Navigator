"""Package the rendered PNG representations as a modern ICNS resource."""
import struct
import sys
from pathlib import Path

iconset, destination = map(Path, sys.argv[1:])
representations = {
    "icp4": "icon_16x16",
    "icp5": "icon_32x32",
    "icp6": "icon_32x32@2x",
    "ic07": "icon_128x128",
    "ic08": "icon_256x256",
    "ic09": "icon_512x512",
    "ic10": "icon_512x512@2x",
    "ic11": "icon_16x16@2x",
    "ic12": "icon_32x32@2x",
    "ic13": "icon_128x128@2x",
    "ic14": "icon_256x256@2x",
}
chunks = bytearray()
for kind, name in representations.items():
    content = (iconset / (name + ".png")).read_bytes()
    if not content.startswith(b"\x89PNG\r\n\x1a\n"):
        raise ValueError(name + " ist keine PNG-Datei")
    chunks.extend(struct.pack(">4sI", kind.encode("ascii"), len(content) + 8))
    chunks.extend(content)
destination.write_bytes(struct.pack(">4sI", b"icns", len(chunks) + 8) + chunks)

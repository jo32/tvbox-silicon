#!/usr/bin/env python3
"""Prepares the turntable model for the app (App/Turntable/turntable.glb).

The model comes from the Forma build in this folder (turntable.forma, build.py, motion.py; see README.md). Its sample prints
(sleeve front and back, record label) are replaced at run time by the song's cover, so this swaps them for a 4x4 grey picture,
and drops the vinyl's anisotropy texture, which SceneKit doesn't use. Everything else is kept as it is.

Usage: Design/turntable/prepare.py SOURCE.glb [OUT.glb]
"""

import json
import struct
import sys
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
REPLACED = {"Sleeve front print", "Sleeve back print", "Record label print"}


def grey_png(side=4, level=128):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    rows = b"".join(b"\0" + bytes([level, level, level]) * side for _ in range(side))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", side, side, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


def read(path):
    data = path.read_bytes()
    magic, version, length = struct.unpack_from("<4sII", data)
    if (magic, version) != (b"glTF", 2) or length != len(data):
        raise SystemExit(f"{path}: not a glTF 2.0 binary")
    json_length, = struct.unpack_from("<I", data, 12)
    document = json.loads(data[20:20 + json_length])
    start = 20 + json_length
    binary_length, = struct.unpack_from("<I", data, start)
    return document, data[start + 8:start + 8 + binary_length]


def main():
    source = Path(sys.argv[1])
    out = Path(sys.argv[2]) if len(sys.argv) > 2 else ROOT / "App/Turntable/turntable.glb"
    document, binary = read(source)

    # The pictures the prints use, and the anisotropy texture.
    replaced_images = set()
    for material in document.get("materials", []):
        texture = material.get("pbrMetallicRoughness", {}).get("baseColorTexture")
        if material.get("name") in REPLACED and texture:
            replaced_images.add(document["textures"][texture["index"]]["source"])
        if "KHR_materials_anisotropy" in material.get("extensions", {}):
            del material["extensions"]["KHR_materials_anisotropy"]
            if not material["extensions"]:
                del material["extensions"]
    document["extensionsUsed"] = [e for e in document.get("extensionsUsed", []) if e != "KHR_materials_anisotropy"]
    if not document["extensionsUsed"]:
        del document["extensionsUsed"]
    used_textures = {material["pbrMetallicRoughness"]["baseColorTexture"]["index"]
                     for material in document.get("materials", [])
                     if "baseColorTexture" in material.get("pbrMetallicRoughness", {})}
    used_images = {document["textures"][index]["source"] for index in used_textures}

    # Rebuild the binary chunk view by view, 4-byte aligned, with the replaced and unused pictures small.
    image_views = {image["bufferView"]: index for index, image in enumerate(document.get("images", [])) if "bufferView" in image}
    payload = bytearray()
    for index, view in enumerate(document["bufferViews"]):
        start = view.get("byteOffset", 0)
        data = binary[start:start + view["byteLength"]]
        image = image_views.get(index)
        if image is not None and (image in replaced_images or image not in used_images):
            data = grey_png()
            document["images"][image]["mimeType"] = "image/png"
        payload.extend(b"\0" * (-len(payload) % 4))
        view["byteOffset"] = len(payload)
        view["byteLength"] = len(data)
        payload.extend(data)
    payload.extend(b"\0" * (-len(payload) % 4))
    document["buffers"] = [{"byteLength": len(payload)}]

    content = json.dumps(document, separators=(",", ":")).encode()
    content += b" " * (-len(content) % 4)
    with out.open("wb") as file:
        file.write(struct.pack("<4sII", b"glTF", 2, 28 + len(content) + len(payload)))
        file.write(struct.pack("<I4s", len(content), b"JSON"))
        file.write(content)
        file.write(struct.pack("<I4s", len(payload), b"BIN\0"))
        file.write(payload)
    print(f"{out}: {out.stat().st_size:,} bytes (from {source.stat().st_size:,})")


if __name__ == "__main__":
    main()

"""Export the Forma scene and embed its three printed surfaces in a single GLB."""

from itertools import combinations
from pathlib import Path
from tempfile import TemporaryDirectory
import json
import math
import struct
import subprocess

from motion import add_animation

ROOT = Path(__file__).resolve().parent
PRINTS = {
    "Sleeve front print": "sleeve-front.png",
    "Sleeve back print": "sleeve-back.png",
    "Record label print": "record-label.png",
    "Vinyl groove print": "vinyl-grooves.png",
}


def read_glb(path):
    data = path.read_bytes()
    magic, version, length = struct.unpack_from("<4sII", data)
    if (magic, version, length) != (b"glTF", 2, len(data)):
        raise ValueError("Expected a complete glTF 2.0 binary")
    json_size, json_type = struct.unpack_from("<I4s", data, 12)
    binary_offset = 20 + json_size
    bin_size, bin_type = struct.unpack_from("<I4s", data, binary_offset)
    if (json_type, bin_type) != (b"JSON", b"BIN\0") or binary_offset + 8 + bin_size != length:
        raise ValueError("Unexpected GLB chunks")
    return json.loads(data[20:binary_offset]), bytearray(data[binary_offset + 8:])


def write_glb(path, document, binary):
    document["buffers"][0]["byteLength"] = len(binary)
    content = json.dumps(document, separators=(",", ":")).encode()
    content += b" " * (-len(content) % 4)
    binary += b"\0" * (-len(binary) % 4)
    with path.open("wb") as file:
        file.write(struct.pack("<4sII", b"glTF", 2, 28 + len(content) + len(binary)))
        file.write(struct.pack("<I4s", len(content), b"JSON"))
        file.write(content)
        file.write(struct.pack("<I4s", len(binary), b"BIN\0"))
        file.write(binary)


def add_view(document, binary, payload, **attributes):
    binary.extend(b"\0" * (-len(binary) % 4))
    views = document["bufferViews"]
    views.append({"buffer": 0, "byteOffset": len(binary), "byteLength": len(payload), **attributes})
    binary.extend(payload)
    return len(views) - 1


def read_vectors(document, binary, primitive, attribute):
    accessor = document["accessors"][primitive["attributes"][attribute]]
    view = document["bufferViews"][accessor["bufferView"]]
    if (accessor["componentType"], accessor["type"]) != (5126, "VEC3"):
        raise ValueError(f"Expected float XYZ data for {attribute}")
    start = view.get("byteOffset", 0) + accessor.get("byteOffset", 0)
    stride = view.get("byteStride", 12)
    return [struct.unpack_from("<3f", binary, start + stride*i) for i in range(accessor["count"])]


def planar_uv(points, *, circular, rotate_label, back):
    # Forma exports Y-up. In the plane of the artwork, glTF -Z is the back of the deck.
    plane = [(x, -z) for x, _, z in points]
    if circular:
        x_basis, y_basis = (1, 0), (0, 1)
    else:
        if len(plane) != 4:
            raise ValueError("The sleeve print must be a four-corner face")
        edges = [(b[0] - a[0], b[1] - a[1]) for a, b in combinations(plane, 2)]
        edges.sort(key=lambda vector: math.hypot(*vector))
        dx, dy = max(edges[:4], key=lambda vector: abs(vector[0]))
        length = math.hypot(dx, dy)
        dx, dy = math.copysign(1, dx)*dx/length, math.copysign(1, dx)*dy/length
        x_basis, y_basis = (dx, dy), (-dy, dx)
    u, north = zip(*[
        (x*x_basis[0] + y*x_basis[1], x*y_basis[0] + y*y_basis[1])
        for x, y in plane
    ])
    u_span, v_span = max(u) - min(u), max(north) - min(north)
    uv = [((x - min(u))/u_span, (max(north) - y)/v_span) for x, y in zip(u, north)]
    # Layout the rear print as viewed from below and the LP label upside down from the front.
    if back:
        return [(1 - u, v) for u, v in uv]
    if rotate_label:
        return [(1 - u, 1 - v) for u, v in uv]
    return uv


def vinyl_tangent(normal):
    # Project the print's U axis onto the surface. At the vertical seam,
    # use a perpendicular direction when that projection degenerates.
    nx, ny, nz = normal
    length = math.hypot(nx, ny, nz)
    nx, ny, nz = nx/length, ny/length, nz/length
    tangent = (1 - nx*nx, -nx*ny, -nx*nz)
    magnitude = math.hypot(*tangent)
    if magnitude < 1e-5:
        tangent = (-nz*nx, -nz*ny, 1 - nz*nz)
        magnitude = math.hypot(*tangent)
    x, y, z = (v/magnitude for v in tangent)
    sign = -1 if nx*y - ny*x < 0 else 1
    return x, y, z, sign


def embed_prints(document, binary):
    document["images"] = []
    document["textures"] = []
    document["samplers"] = [{"magFilter": 9729, "minFilter": 9987, "wrapS": 33071, "wrapT": 33071}]
    printed_materials = {}
    for index, material in enumerate(document["materials"]):
        name = material["name"]
        if name not in PRINTS:
            continue
        filename = PRINTS[name]
        view = add_view(document, binary, (ROOT / "textures" / filename).read_bytes())
        image = len(document["images"])
        document["images"].append({"name": filename, "bufferView": view, "mimeType": "image/png"})
        document["textures"].append({"sampler": 0, "source": image})
        pbr = material["pbrMetallicRoughness"]
        pbr["baseColorFactor"] = [1, 1, 1, 1]
        pbr["baseColorTexture"] = {"index": image}
        printed_materials[index] = name

    vinyl = next(material for material in document["materials"] if material["name"] == "Vinyl groove print")
    filename = "vinyl-direction.png"
    view = add_view(document, binary, (ROOT / "textures" / filename).read_bytes())
    image = len(document["images"])
    document["images"].append({"name": filename, "bufferView": view, "mimeType": "image/png"})
    texture = len(document["textures"])
    document["textures"].append({"sampler": 0, "source": image})
    extension = "KHR_materials_anisotropy"
    document.setdefault("extensionsUsed", []).append(extension)
    vinyl.setdefault("extensions", {})[extension] = {
        "anisotropyStrength": 0.88,
        "anisotropyTexture": {"index": texture},
    }

    applied = set()
    for mesh in document["meshes"]:
        for primitive in mesh["primitives"]:
            name = printed_materials.get(primitive["material"])
            if name is None:
                continue
            positions = read_vectors(document, binary, primitive, "POSITION")
            uv = planar_uv(
                positions,
                circular=name in {"Record label print", "Vinyl groove print"},
                rotate_label=name == "Record label print",
                back=name == "Sleeve back print",
            )
            payload = b"".join(struct.pack("<2f", u, v) for u, v in uv)
            view = add_view(document, binary, payload, target=34962)
            primitive["attributes"]["TEXCOORD_0"] = len(document["accessors"])
            document["accessors"].append({
                "bufferView": view, "componentType": 5126, "count": len(uv), "type": "VEC2"
            })
            if name == "Vinyl groove print":
                normals = read_vectors(document, binary, primitive, "NORMAL")
                tangents = [vinyl_tangent(normal) for normal in normals]
                data = b"".join(struct.pack("<4f", *tangent) for tangent in tangents)
                tangent_view = add_view(document, binary, data, target=34962)
                primitive["attributes"]["TANGENT"] = len(document["accessors"])
                document["accessors"].append({
                    "bufferView": tangent_view, "componentType": 5126, "count": len(tangents), "type": "VEC4"
                })
            applied.add(name)
    if applied != PRINTS.keys():
        raise ValueError(f"Missing printed surfaces: {', '.join(PRINTS.keys() - applied)}")


def main():
    with TemporaryDirectory(prefix="forma-turntable-") as directory:
        base = Path(directory) / "geometry.glb"
        result = subprocess.run(
            ["forma", "eval", "--strict", "--scene", "--out", str(base), str(ROOT / "turntable.forma")],
            capture_output=True, text=True
        )
        if result.returncode:
            raise SystemExit(result.stderr + result.stdout)
        print(result.stdout.splitlines()[0])
        if result.stderr:
            print(result.stderr.rstrip())
        document, binary = read_glb(base)
        embed_prints(document, binary)
        add_animation(document, binary, add_view, ROOT / "motion.json")
        output = ROOT / "sony-ps-lx300usb.glb"
        write_glb(output, document, binary)
        print(f"Saved {output} with {len(document['images'])} embedded textures")


if __name__ == "__main__":
    main()

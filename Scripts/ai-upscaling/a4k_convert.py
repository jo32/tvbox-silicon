"""Turns an Anime4K CNN mpv shader (.glsl) into the app's model file (.a4k).

The shaders are plain convolutions: each pass sums `mat4(...) * go_k(dx, dy)` (3x3) or `mat4(...) * g_k` (1x1) terms
over saved feature maps, with ReLU or negated ReLU (CReLU) on the inputs, plus a bias; the last pass rearranges the
final maps (depth to space) and adds the picture enlarged. The app runs them with one generic Metal kernel.

File: "A4K1", u32 header length, JSON header, then little-endian float32 weights.
Header: {"name", "scale": 2|1, "maps": [names], "passes": [{"out": map, "terms": n, "offset": float index}],
         "final": {"kind": "depthToSpace"|"residual", "maps": [map, ...]}}
Each term is 20 floats: input map index, sign (+1 ReLU / -1 negated ReLU / 0 raw), dx, dy, then the column-major mat4.
Each pass's 4 bias floats follow its terms.
"""
import json, re, struct, sys

def floats(text):
    return [float(v) for v in text.split(",")]

def parse(path):
    src = open(path).read()
    blocks = re.split(r"(?m)^//!DESC ", src)[1:]
    maps, passes, final = ["MAIN"], [], None
    weights = []
    for block in blocks:
        desc = block.splitlines()[0].strip()
        binds = re.findall(r"(?m)^//!BIND (\S+)", block)
        save = re.search(r"(?m)^//!SAVE (\S+)", block).group(1)
        width = re.search(r"(?m)^//!WIDTH (.+)$", block).group(1)
        if "Depth-to-Space" in desc:
            last = [b for b in binds if b != "MAIN"]
            final = {"kind": "depthToSpace", "maps": [maps.index(b) for b in last]}
            final["source"] = block[block.index("vec4 hook()"):]
            continue
        if save == "MAIN":
            # Restore: the last convolution's result is added to the picture.
            body = block[block.index("vec4 hook()"):]
            assert "return result + MAIN_tex(MAIN_pos);" in body, desc
            save = "RESULT"
            final = {"kind": "residual", "maps": [len(maps)], "source": body[-200:]}
        macros = {}
        for line in re.findall(r"(?m)^#define .*$", block):
            m = re.match(r"#define (go_\d+)\(x_off, y_off\) \(max\((-?)\((\w+)_texOff\(vec2\(x_off, y_off\)\)\), 0\.0\)\)", line)
            if m:
                macros[m.group(1)] = (m.group(3), -1 if m.group(2) else 1, True); continue
            m = re.match(r"#define (go_\d+)\(x_off, y_off\) \((\w+)_texOff\(vec2\(x_off, y_off\)\)\)", line)
            if m:
                macros[m.group(1)] = (m.group(2), 0, True); continue
            m = re.match(r"#define (g_\d+) \(max\((-?)\((\w+)_tex\(\w+_pos\)\), 0\.0\)\)", line)
            if m:
                macros[m.group(1)] = (m.group(3), -1 if m.group(2) else 1, False); continue
            raise SystemExit(f"{path}: unknown macro {line}")
        body = block[block.index("vec4 hook()"):]
        terms = []
        for mat, name, args in re.findall(r"mat4\(([^)]*)\) \* (go_\d+|g_\d+)(?:\(([^)]*)\))?", body):
            tex, sign, offset = macros[name]
            dx, dy = (floats(args) if offset else (0.0, 0.0))
            m = floats(mat)
            assert len(m) == 16, desc
            terms.append([float(maps.index(tex)), float(sign), dx, dy] + m)
        bias = re.search(r"result \+= vec4\(([^)]*)\);", body)
        bias = floats(bias.group(1)) if bias else [0.0] * 4
        if save not in maps:
            maps.append(save)
        offset = len(weights)
        for t in terms:
            weights.extend(t)
        weights.extend(bias)
        passes.append({"out": maps.index(save), "terms": len(terms), "offset": offset, "desc": desc})
    return maps, passes, final, weights

def main(src, dst, name):
    maps, passes, final, weights = parse(src)
    body = final.pop("source")
    scale = 2 if final["kind"] == "depthToSpace" else 1
    # The final pass reads channel i0.y * 2 + i0.x of map k for color k (one map: the same value in R, G, B).
    header = json.dumps({"name": name, "scale": scale, "maps": maps, "passes": [{k: p[k] for k in ("out", "terms", "offset")} for p in passes],
                         "final": final}, separators=(",", ":")).encode()
    with open(dst, "wb") as f:
        f.write(b"A4K1" + struct.pack("<I", len(header)) + header)
        f.write(struct.pack(f"<{len(weights)}f", *weights))
    print(name, "maps", len(maps), "passes", len(passes), "terms", [p["terms"] for p in passes], "final", final, "floats", len(weights))
    print("final body:", body.replace("\n", " ")[:400])

if __name__ == "__main__":
    main(*sys.argv[1:4])

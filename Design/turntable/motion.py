"""Attach the reconstructed transport motion to the Forma-generated scene."""

from bisect import bisect_right
from itertools import pairwise
import json
import math
import struct


HINGE = (0, 51.9986, -171.364)
ARM = (138.658, 70.0433, -119.001)
DISC = (-8.31, 63.98, 7.40)
PLATTER = (-8.31, 61.8827, 7.40)
GUARD = (147.501, 67.34, 80.964)


def axis_quaternion(axis, degrees):
    angle = math.radians(degrees) / 2
    q = [0, 0, 0, math.cos(angle)]
    q[axis] = math.sin(angle)
    return q


def combine(a, b):
    ax, ay, az, aw = a
    bx, by, bz, bw = b
    return [
        aw*bx + ax*bw + ay*bz - az*by,
        aw*by - ax*bz + ay*bw + az*bx,
        aw*bz + ax*by - ay*bx + az*bw,
        aw*bw - ax*bx - ay*by - az*bz,
    ]


def set_pivot(document, node, pivot, translation):
    node["translation"] = [v/1000 for v in translation]
    for index in node["children"]:
        child = document["nodes"][index]
        original = child.get("translation", (0, 0, 0))
        child["translation"] = [v - p/1000 for v, p in zip(original, pivot)]


def sample_curve(keys, output_times):
    """Evaluate a shape-preserving cubic with continuous velocity at the keys."""
    times, values = zip(*keys)
    steps = [b - a for a, b in pairwise(times)]
    rates = [(b - a) / step for (a, b), step in zip(pairwise(values), steps)]
    tangents = [0.0]
    for index, (before, after) in enumerate(pairwise(rates), 1):
        if before * after <= 0:
            tangents.append(0.0)
        else:
            previous, following = steps[index - 1:index + 1]
            left = 2 * following + previous
            right = following + 2 * previous
            tangents.append((left + right) / (left / before + right / after))
    tangents.append(0.0)

    samples = []
    for time in output_times:
        i = min(bisect_right(times, time) - 1, len(steps) - 1)
        step = steps[i]
        u = (time - times[i]) / step
        v = 1 - u
        samples.append(
            v * v * ((1 + 2*u) * values[i] + u * step * tangents[i])
            + u * u * ((3 - 2*u) * values[i + 1] - v * step * tangents[i + 1])
        )
    return samples


def add_animation(document, binary, add_view, motion_path):
    motion = json.loads(motion_path.read_text())
    load_duration = motion["transport_duration"]
    lid_duration = motion["lid_duration"]
    turn_period = motion["turn_period"]
    full_duration = load_duration + lid_duration
    indexed_nodes = {node.get("name"): i for i, node in enumerate(document["nodes"])}

    for name, pivot, start in (
        ("Dust cover", HINGE, HINGE), ("Tonearm", ARM, ARM),
        ("Record", DISC, motion["record_center_mm"][0][1:]), ("Platter", PLATTER, PLATTER),
    ):
        set_pivot(document, document["nodes"][indexed_nodes[name]], pivot, start)
    guard = document["nodes"][indexed_nodes["Stylus guard"]]
    set_pivot(document, guard, GUARD, [value - arm for value, arm in zip(GUARD, ARM)])

    def accessor(values, size, bounds=False):
        payload = struct.pack(f"<{len(values)*size}f", *(x for row in values for x in row))
        view = add_view(document, binary, payload)
        item = {
            "bufferView": view, "componentType": 5126,
            "count": len(values), "type": "SCALAR" if size == 1 else f"VEC{size}",
        }
        if bounds:
            item.update({"min": list(values[0]), "max": list(values[-1])})
        document["accessors"].append(item)
        return len(document["accessors"]) - 1

    def clip(name, duration, transport_time, lid_progress, spinning=False):
        samples = round(duration * 120)
        times = [i * duration / samples for i in range(samples + 1)]
        source_times = [transport_time(t) for t in times]

        def sample(track_name, column=1):
            track = motion[track_name]
            if track[0][0] != 0 or track[-1][0] != load_duration:
                raise ValueError(f"{track_name} must span the full transport")
            if any(a[0] >= b[0] for a, b in pairwise(track)):
                raise ValueError(f"{track_name} must have increasing key times")
            return sample_curve([(row[0], row[column]) for row in track], source_times)

        record_path = [(x / 1000, y / 1000, z / 1000)
                       for x, y, z in zip(*(sample("record_center_mm", i) for i in (1, 2, 3)))]
        pitches = sample("tonearm_pitch_yaw_deg")
        yaws = sample("tonearm_pitch_yaw_deg", 2)
        arm = [combine(axis_quaternion(1, yaw), axis_quaternion(0, pitch))
               for pitch, yaw in zip(pitches, yaws)]
        guard_rotations = [axis_quaternion(0, angle) for angle in sample("stylus_guard_deg")]
        cover = [axis_quaternion(0, 54 * ease(lid_progress(t))) for t in times]
        tracks = [
            ("Dust cover", "rotation", cover, 4),
            ("Tonearm", "rotation", arm, 4),
            ("Stylus guard", "rotation", guard_rotations, 4),
            ("Record", "translation", record_path, 3),
        ]
        if spinning:
            spin = [axis_quaternion(1, -360 * t / duration) for t in times]
            tracks.extend([("Platter", "rotation", spin, 4), ("Record", "rotation", spin, 4)])

        time_accessor = accessor([(t,) for t in times], 1, bounds=True)
        channels, samplers = [], []
        for node, path, values, size in tracks:
            output = accessor(values, size)
            channels.append({"sampler": len(samplers), "target": {"node": indexed_nodes[node], "path": path}})
            samplers.append({"input": time_accessor, "output": output, "interpolation": "LINEAR"})
        return {"name": name, "samplers": samplers, "channels": channels}

    def ease(fraction):
        u = min(1, max(0, fraction))
        return u * u * (3 - 2*u)

    document["animations"] = [
        clip("Play", full_duration, lambda t: min(t, load_duration),
             lambda t: (t - load_duration) / lid_duration),
        clip("Pause", lid_duration, lambda t: load_duration, lambda t: 1 - t / lid_duration),
        clip("Stop", full_duration, lambda t: min(load_duration, max(0, full_duration - t)),
             lambda t: 1 - t / lid_duration),
        clip("Playback", turn_period, lambda t: load_duration, lambda t: 1, spinning=True),
    ]

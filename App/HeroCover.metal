#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// A hero's cover while it loads (fBm breath dots) and as it arrives (Halftone grow); see HeroCover.swift. Positions are
// in points. Each dot's level comes from the CPU, one float per dot, row by row: no noise is worked out here.

namespace hero {
    // A dot's level, or -1 off the grid.
    inline float level(device const float *levels, int count, int cols, int rows, int col, int row) {
        if (col < 0 || row < 0 || col >= cols || row >= rows) return -1.0;
        int index = row * cols + col;
        return index < count ? levels[index] : -1.0;
    }

    inline float2 centre(float2 origin, float pitch, int col, int row) { return origin + float2(col, row) * pitch; }

    // Dots dim within a few dots of the box's edges (8 to 72 pt at the heroes' 20 pt pitch), and with `foot` fade at its
    // foot as a hero's cover fades into the page.
    inline float vignette(float2 c, float2 box, float pitch, float foot = 1.0) {
        float edge = min(min(c.x, c.y), min(box.x - c.x, box.y - c.y));
        float fade = 1.0 - foot * smoothstep(0.72, 1.0, c.y / box.y);
        return (0.45 + 0.55 * smoothstep(0.4 * pitch, 3.6 * pitch, edge)) * fade;
    }

    // The shockwave's glow, inside to out: blue, violet, pink, peach.
    inline half3 ramp(float x) {
        float u = saturate((x + 1.5) / 3.0) * 3.0;
        half3 c0 = half3(0.314h, 0.549h, 1.0h), c1 = half3(0.627h, 0.431h, 1.0h);
        half3 c2 = half3(1.0h, 0.431h, 0.706h), c3 = half3(1.0h, 0.745h, 0.549h);
        if (u < 1.0) return mix(c0, c1, half(smoothstep(0.0, 1.0, u)));
        if (u < 2.0) return mix(c1, c2, half(smoothstep(0.0, 1.0, u - 1.0)));
        return mix(c2, c3, half(smoothstep(0.0, 1.0, u - 2.0)));
    }
}

// The waiting dots: radius 0.55 pt to dotSize * pitch and opacity 0.1 to 1 with the level, and a soft halo (a Gaussian
// of 0.3 pitch, strength level^2) summed over the dot's own cell and its eight neighbours so halos cross cells cleanly.
[[ stitchable ]] half4 heroDots(float2 position, half4 color, float2 box, float2 origin, float pitch, float dotSize,
                                float glow, float pixel, float cols, float rows, float foot, device const float *levels, int count) {
    int nc = int(cols), nr = int(rows);
    float2 grid = (position - origin) / pitch;
    int col = int(round(grid.x)), row = int(round(grid.y));
    float inverse = 1.0 / (2.0 * 0.09 * pitch * pitch);
    float disc = 0.0, halo = 0.0;
    for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
            float v = hero::level(levels, count, nc, nr, col + dx, row + dy);
            if (v < 0.0) continue;
            float2 c = hero::centre(origin, pitch, col + dx, row + dy);
            float vignette = hero::vignette(c, box, pitch, foot);
            float d = distance(position, c);
            float radius = mix(0.55, dotSize * pitch, v);
            disc = max(disc, mix(0.1, 1.0, v) * vignette * saturate((radius - d) / pixel + 0.5));
            halo += v * v * vignette * exp(-d * d * inverse);
        }
    }
    float alpha = saturate(disc + glow * 0.5 * halo);
    half ink = 0.949h * half(alpha);
    return half4(ink, ink, ink, half(alpha));
}

// Halftone grow over the arriving cover. progress is the eased reveal, 0 to 1, and linear the same in plain time: the
// eased curve is so fast in that dots swelling on it were gone in a tenth of a second, so they swell and the picture
// focuses on plain time, over the hero's own dark ground until the picture takes over. Each dot takes the cover's colour
// averaged over its cell and swells to half the pitch until the dots touch; over the second half the picture focuses in.
// Throughout, the picture is read about the box's centre at 1 + zoom * (1 - progress), and a shockwave ring runs out to
// 1.25 half-diagonals, pushing the picture outward. Wherever the picture is read from a moved place, red is read from
// further along the move and blue from less, so colour splits only where the picture moves.
[[ stitchable ]] half4 heroReveal(float2 position, SwiftUI::Layer layer, float2 box, float2 origin, float pitch,
                                  float dotSize, float pixel, float cols, float rows, float progress, float linear,
                                  float zoom, float bend, float dispersion, half4 ground, device const float *levels, int count) {
    // Each output pixel reads the cover at most 19 times (4 for its dot's colour, 3 for the colour split, 12 for the
    // softness), and only for the reveal's 1.6 s.
    float R = progress;
    float2 mid = box * 0.5;
    float halfDiagonal = length(mid);

    // The shockwave: stretches beyond the ring and squeezes behind it.
    float strength = smoothstep(0.0, 0.08, R) * (1.0 - smoothstep(0.55, 1.0, R));
    float2 away = position - mid;
    float distanceOut = length(away);
    float2 direction = distanceOut > 0.001 ? away / distanceOut : float2(0.0);
    float x = (distanceOut - 1.25 * halfDiagonal * R) / (0.12 * halfDiagonal);
    float z = 0.75 * x;
    float push = bend * 1.6 * 2.33 * z * exp(-z * z) * strength;
    float2 moved = position - direction * push;
    float scale = 1.0 + zoom * (1.0 - R);

    // Halftone.
    float grow = smoothstep(0.0, 0.45, linear);
    float focus = smoothstep(0.35, 1.0, linear);
    int nc = int(cols), nr = int(rows);
    float2 grid = (moved - origin) / pitch;
    int col = int(round(grid.x)), row = int(round(grid.y));
    float2 c = hero::centre(origin, pitch, col, row);
    float v = max(hero::level(levels, count, nc, nr, col, row), 0.0);
    float q = 0.25 * pitch;
    half4 cell = 0.25h * (layer.sample(mid + (c + float2(-q, -q) - mid) / scale) + layer.sample(mid + (c + float2(q, -q) - mid) / scale)
                        + layer.sample(mid + (c + float2(-q, q) - mid) / scale) + layer.sample(mid + (c + float2(q, q) - mid) / scale));
    float radius = mix(mix(0.55, dotSize * pitch, v), 0.5 * pitch, grow);
    float inside = saturate((radius - distance(moved, c)) / pixel + 0.5);
    half4 ink = half4(0.949h, 0.949h, 0.949h, 1.0h) * half(mix(0.1, 1.0, v) * hero::vignette(c, box, pitch));
    half4 dots = mix(ink, cell, half(grow)) * half(inside);
    half4 result = dots + ground * (1.0h - dots.a);

    // The picture, focusing in from soft.
    if (focus > 0.0) {
        float2 at = mid + (moved - mid) / scale;
        float2 move = at - position;
        half4 picture = layer.sample(at);
        if (dispersion > 0.0 && dot(move, move) > 0.0625) {
            picture.r = layer.sample(position + move * (1.0 + dispersion)).r;
            picture.b = layer.sample(position + move * (1.0 - dispersion)).b;
        }
        float soft = 0.5 * pitch * pow(1.0 - focus, 1.2);
        if (soft > 0.35) {
            // A disc of taps on a golden-angle spiral, turned at random per pixel: soft without ghost copies.
            float turn = fract(sin(dot(floor(position * 2.0), float2(12.9898, 78.233))) * 43758.5453) * 6.2831853;
            half4 blur = half4(0.0h);
            for (int i = 0; i < 12; i++) {
                float angle = float(i) * 2.3999632 + turn;
                float reach = soft * sqrt((float(i) + 0.5) / 12.0);
                blur += layer.sample(at + reach * float2(cos(angle), sin(angle)));
            }
            picture = mix(picture, blur / 12.0h, half(saturate(soft / (0.15 * pitch))));
        }
        result = mix(result, picture, half(focus));
    }

    // A faint glow riding the ring, added light, only where the cover already is: its dots and the focusing picture.
    float glow = strength * exp(-0.5 * x * x) * 0.16;
    if (glow > 0.002) {
        half3 light = hero::ramp(x) * half(glow * max(focus, float(dots.a) * grow));
        result.rgb = result.rgb + light - result.rgb * light;
    }
    return result;
}

// The player's loading mark (BreathingDots): the same dots in a small round field, dimming toward its rim, with bigger
// dots for their pitch so a few dozen still read, and the same soft halo.
[[ stitchable ]] half4 dotTile(float2 position, half4 color, float2 box, float2 origin, float pitch, float pixel,
                               float cols, float rows, half4 ink, device const float *levels, int count) {
    int nc = int(cols), nr = int(rows);
    float2 mid = box * 0.5;
    float rim = 0.5 * min(box.x, box.y);
    float2 grid = (position - origin) / pitch;
    int col = int(round(grid.x)), row = int(round(grid.y));
    float inverse = 1.0 / (2.0 * 0.09 * pitch * pitch);
    float disc = 0.0, halo = 0.0;
    for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
            float v = hero::level(levels, count, nc, nr, col + dx, row + dy);
            if (v < 0.0) continue;
            float2 c = hero::centre(origin, pitch, col + dx, row + dy);
            float within = 1.0 - smoothstep(0.5 * rim, rim, distance(c, mid));
            if (within <= 0.0) continue;
            float d = distance(position, c);
            float radius = mix(0.12, 0.36, v) * pitch;
            disc = max(disc, mix(0.2, 1.0, v) * within * saturate((radius - d) / pixel + 0.5));
            halo += v * v * within * exp(-d * d * inverse);
        }
    }
    float alpha = saturate(disc + 0.25 * halo);
    return ink * half(alpha);
}

namespace leave {
    inline float hash(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }
    inline float noise(float2 p) {
        float2 i = floor(p), f = p - i;
        float2 u = f * f * (3.0 - 2.0 * f);
        return mix(mix(hash(i), hash(i + float2(1, 0)), u.x), mix(hash(i + float2(0, 1)), hash(i + float2(1, 1)), u.x), u.y);
    }
}

// The player's wait leaving as the video comes in (DotLeave in DotPatterns.swift): the waiting layer opens in the
// reveal's shape onto the video under it. progress is the eased reveal; kind is the reveal's number in DotReveal; seconds is how long it has run. A thin white line rides the front, fading as the reveal
// ends; Halftone, Denoise and Cell Bloom also send a ring across, with a faint four-colour glow on the part already open.
[[ stitchable ]] half4 dotLeave(float2 position, SwiftUI::Layer layer, float2 size, float progress, float kind, float seconds,
                                float pitch, float scale) {
    half4 base = layer.sample(position);
    float R = progress;
    float2 mid = size * 0.5;
    float halfDiagonal = length(mid);
    float2 away = position - mid;
    float distanceOut = length(away);
    int reveal = int(kind + 0.5);
    float open = 0.0;
    // Signed distance in points to the front, open side positive; very large where a reveal has no front line.
    float front = 1e4;
    if (reveal == 0) {
        // Lens: a circle grows from the centre to cover the box.
        front = (1.3 * R - 0.1) * halfDiagonal - distanceOut;
        open = smoothstep(-1.5, 1.5, front);
    } else if (reveal == 1) {
        // Halftone: a hole grows in every dot's cell until they meet.
        float2 cell = floor(position / pitch);
        float2 centre = (cell + 0.5) * pitch;
        float radius = saturate(1.25 * R - 0.15 * leave::hash(cell)) * 0.75 * pitch;
        open = saturate((radius - distance(position, centre)) / 0.8 + 0.5);
    } else if (reveal == 2) {
        // Unzip: opens from the middle outward, its edges waving with the helix until they settle straight.
        float unit = size.y / 306.0;
        float limit = R * (mid.y + 30.0 * unit) + 22.0 * unit * sin(position.x / (44.0 * unit) - 1.8 * seconds) * (1.0 - R);
        front = limit - abs(position.y - mid.y);
        open = smoothstep(-1.5, 1.5, front);
    } else if (reveal == 3) {
        // Denoise: the layer thins out under grain that refreshes 24 times a second.
        float grain = leave::hash(floor(position / 1.5) + floor(seconds * 24.0) * float2(17.0, 31.0)) - 0.5;
        open = saturate(R + grain * 0.9 * (1.0 - R) * (1.0 - R));
    } else if (reveal == 4) {
        // Spiral wipe: one arm sweeps out from the centre.
        float turn = fract(atan2(away.y, away.x) / 6.2831853 + 1.0);
        float key = 0.72 * distanceOut / halfDiagonal + 0.28 * turn;
        front = (1.12 * R - 0.06 - key) * halfDiagonal;
        open = smoothstep(-1.5, 1.5, front);
    } else if (reveal == 5) {
        // Dissolve: a smooth two-octave noise map opening where it is below the threshold.
        float2 q = position / (size.y * 0.22);
        float n = 0.65 * leave::noise(q) + 0.35 * leave::noise(q * 2.0 + 7.3);
        float edge = 1.3 * R - 0.15 - n;
        open = smoothstep(-0.03, 0.03, edge);
        front = edge * size.y * 0.25;
    } else if (reveal == 6) {
        // Interference: the four-sine sum as a threshold map, still moving.
        float2 q = position / scale;
        float r = distanceOut / scale;
        float sum = sin(2.6 * q.x + 0.9 * seconds) + sin(3.1 * q.y - 1.1 * seconds) + sin(2.2 * (q.x + q.y) + 0.7 * seconds)
                  + sin(4.4 * r - 1.5 * seconds);
        float edge = 1.25 * R - 0.1 - (0.5 + 0.125 * sum);
        open = smoothstep(-0.02, 0.02, edge);
        front = edge * 0.8 * scale;
    } else if (reveal == 7) {
        // Stream: rows arrive from the top; the band just above the front still breaks up in blocks, small where it meets
        // the finished rows and growing to 16 points at the front.
        float line = (1.22 * R - 0.06) * size.y;
        float band = 0.16 * size.y;
        front = line - position.y;
        if (front <= 0.0) {
            open = 0.0;
        } else if (front >= band) {
            open = 1.0;
        } else {
            float depth = front / band;
            float block = mix(16.0, 2.0, depth);
            open = step(1.0 - depth, leave::hash(floor(position / block) + block));
        }
    } else {
        // Cell bloom: Voronoi cells about a fifth of the height, each opening as a circle from its seed at its own moment.
        float cellSize = size.y / 5.0;
        float2 g = floor(position / cellSize);
        float best = 1e9;
        float2 seedCell = g;
        for (int dy = -1; dy <= 1; dy++) {
            for (int dx = -1; dx <= 1; dx++) {
                float2 c = g + float2(dx, dy);
                float2 seed = (c + float2(leave::hash(c), leave::hash(c + 3.7))) * cellSize;
                float d = distance(position, seed);
                if (d < best) { best = d; seedCell = c; }
            }
        }
        float start = 0.55 * leave::hash(seedCell + 9.1);
        float radius = saturate((R - start) / (1.0 - start)) * cellSize * 1.3;
        front = radius - best;
        open = smoothstep(-1.5, 1.5, front);
    }

    half4 result = base * half(1.0 - open);
    // The front's thin white line, plain, never coloured.
    float rim = 0.55 * exp(-(front / 1.2) * (front / 1.2)) * (1.0 - smoothstep(0.85, 1.0, R)) * step(abs(front), 1e3);
    result = result + half4(half3(rim), half(rim)) * (1.0h - result.a);

    if (reveal == 1 || reveal == 3 || reveal == 8) {
        float strength = smoothstep(0.0, 0.08, R) * (1.0 - smoothstep(0.55, 1.0, R));
        float x = (distanceOut - 1.25 * halfDiagonal * R) / (0.12 * halfDiagonal);
        float glow = strength * exp(-0.5 * x * x) * 0.16 * open;
        if (glow > 0.002) {
            half3 light = hero::ramp(x) * half(glow);
            result.rgb = result.rgb + light;
            result.a = max(result.a, half(glow));
        }
    }
    return result;
}

#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// The holidays' scenery (see FestivalAtmosphere.swift): the card's sky, the weather over the Holidays page and the
// greeting's metal lettering. Positions are in points. Style 0 is Christmas, 1 New Year, 2 the Spring Festival.

namespace festival {
    inline float hash(float2 p) {
        float3 q = fract(float3(p.xyx) * 0.1031);
        q += dot(q, q.yzx + 33.33);
        return fract((q.x + q.y) * q.z);
    }

    inline float noise(float2 p) {
        float2 i = floor(p), f = fract(p);
        float2 u = f * f * (3.0 - 2.0 * f);
        return mix(mix(hash(i), hash(i + float2(1, 0)), u.x), mix(hash(i + float2(0, 1)), hash(i + float2(1, 1)), u.x), u.y);
    }

    inline float fbm(float2 p) {
        float v = 0.0, a = 0.5;
        for (int i = 0; i < 4; i++) { v += a * noise(p); p = p * 2.03 + 7.1; a *= 0.5; }
        return v;
    }

    // A round light of radius r, its outer `soft` fraction fading out.
    inline float disc(float2 p, float2 c, float r, float soft) { return 1.0 - smoothstep(r * (1.0 - soft), r, distance(p, c)); }

    inline float segment(float2 p, float2 a, float2 b) {
        float2 ab = b - a;
        float t = saturate(dot(p - a, ab) / max(dot(ab, ab), 1e-6));
        return distance(p, a + ab * t);
    }

    // Twinkling stars, `density` of the cells holding one; p is in card heights.
    inline float stars(float2 p, float time, float density) {
        float2 cell = floor(p * 26.0);
        float h = hash(cell);
        if (h > density) return 0.0;
        float2 c = (cell + 0.2 + 0.6 * float2(hash(cell + 3.1), hash(cell + 7.7))) / 26.0;
        float twinkle = 0.45 + 0.55 * sin(time * (1.2 + 3.0 * h / density) + h * 90.0);
        float d = distance(p, c) * 26.0;
        return twinkle * (exp(-d * d * 40.0) + 0.2 * exp(-d * d * 5.0));
    }

    // Christmas night: stars, two aurora curtains, string lights out of focus and snow on the hills.
    inline float3 christmas(float2 p, float2 uv, float aspect, float time, float2 tilt) {
        float3 col = mix(float3(0.01, 0.03, 0.08), float3(0.02, 0.11, 0.13), uv.y);
        col += float3(0.9, 0.95, 1.0) * stars(p + tilt * 0.01, time, 0.14) * (1.0 - uv.y) * 0.9;
        for (int k = 0; k < 2; k++) {
            float fk = float(k);
            float x = p.x + tilt.x * 0.03 * (1.0 + fk);
            float centre = 0.30 + 0.16 * fk + 0.10 * sin(x * 1.4 + time * 0.13 + fk * 2.0)
                + 0.12 * (fbm(float2(x * 1.2 - time * 0.04, fk * 5.0)) - 0.5);
            float d = uv.y - centre;
            // Curtains hang down from a bright lower edge.
            float band = d < 0.0 ? exp(-d * d / 0.03) : exp(-d * d / 0.002);
            float rays = 0.5 + 0.5 * noise(float2(x * 22.0 + fk * 9.0, time * 0.35));
            float pulse = 0.55 + 0.45 * fbm(float2(x * 2.5 + time * 0.12, time * 0.07 + fk * 3.0));
            float3 tint = k == 0 ? float3(0.12, 0.95, 0.55) : float3(0.30, 0.50, 1.0);
            col += tint * band * rays * pulse * 0.45;
        }
        for (int i = 0; i < 9; i++) {
            float fi = float(i);
            float h = hash(float2(fi, 3.7));
            float2 c = float2((fi + 0.5) / 9.0 * aspect + (h - 0.5) * 0.25 + tilt.x * 0.05 * (0.5 + h),
                              0.60 + 0.22 * hash(float2(fi, 9.1)));
            float r = 0.06 + 0.07 * hash(float2(fi, 5.3));
            float twinkle = 0.65 + 0.35 * sin(time * (0.6 + h) + fi * 1.7);
            float3 tint = i % 3 == 0 ? float3(1.0, 0.72, 0.32) : (i % 3 == 1 ? float3(1.0, 0.32, 0.30) : float3(0.45, 1.0, 0.6));
            col += tint * disc(p, c, r, 0.4) * 0.2 * twinkle;
        }
        float hill = 0.87 + 0.035 * sin(p.x * 3.1 + 1.0) + 0.025 * sin(p.x * 7.3 + 2.0);
        float ground = smoothstep(hill, hill + 0.012, uv.y);
        float3 snow = mix(float3(0.72, 0.82, 0.94), float3(0.42, 0.52, 0.70), saturate((uv.y - hill) * 7.0));
        float glint = step(0.985, hash(floor(p * 160.0))) * (0.5 + 0.5 * sin(time * 3.0 + p.x * 50.0));
        return mix(col, snow + glint * 0.6, ground * 0.92);
    }

    // New Year's Eve: fireworks over a city's lit windows.
    inline float3 newYear(float2 p, float2 uv, float aspect, float time, float2 tilt) {
        float3 col = mix(float3(0.03, 0.02, 0.10), float3(0.17, 0.05, 0.25), uv.y);
        col += float3(1.0, 0.92, 0.8) * stars(p + tilt * 0.01, time, 0.1) * (1.0 - uv.y) * 0.7;
        const float3 tints[4] = { float3(1.0, 0.78, 0.30), float3(1.0, 0.35, 0.62), float3(0.40, 0.85, 1.0), float3(0.72, 0.50, 1.0) };
        for (int s = 0; s < 4; s++) {
            float fs = float(s);
            float period = 2.8 + fs * 0.45;
            float t = time + fs * 1.37;
            float cycle = floor(t / period);
            float local = t - cycle * period;
            float2 seed = float2(cycle, fs * 13.0);
            float2 c = float2((0.10 + 0.80 * hash(seed)) * aspect + tilt.x * 0.04, 0.16 + 0.30 * hash(seed + 5.0));
            float3 tint = tints[int(hash(seed + 9.0) * 3.99)];
            const float rise = 0.55, life = 1.8;
            if (local < rise) {
                // The shell climbing, with a short trail.
                float k = local / rise;
                float2 head = mix(float2(c.x, 1.05), c, 1.0 - (1.0 - k) * (1.0 - k));
                float d = segment(p, head, head + float2(0.0, 0.10));
                col += float3(1.0, 0.85, 0.6) * exp(-d * d * 40000.0) * 0.7;
            } else if (local < rise + life) {
                float age = local - rise;
                float k = age / life;
                float fade = (1.0 - k) * (1.0 - k);
                col += tint * exp(-distance_squared(p, c) * 30.0) * exp(-age * 7.0) * 0.7;
                float spread = 0.20 + 0.08 * hash(seed + 2.0);
                // Drag slows the sparks; gravity bends them down.
                float reach = 1.0 - exp(-age * 3.2);
                float2 fall = float2(0.0, 0.06 * age * age);
                // Most of a wide picture is far from any burst: those pixels skip its sparks.
                if (distance(p, c + fall * 0.5) > spread + 0.12) continue;
                for (int i = 0; i < 24; i++) {
                    float fi = float(i);
                    float a = fi / 24.0 * 6.2831 + hash(seed + fi) * 0.25;
                    float2 dir = float2(cos(a), sin(a)) * spread * (0.75 + 0.25 * hash(seed + fi + 11.0));
                    float2 q = c + dir * reach + fall;
                    float2 back = c + dir * max(0.0, reach - 0.22 * (1.0 - k)) + fall * 0.8;
                    float d = segment(p, back, q);
                    float twinkle = k > 0.55 ? 0.5 + 0.5 * sin(time * 40.0 + fi * 3.0) : 1.0;
                    col += tint * (exp(-d * d * 30000.0) * 0.55 + exp(-distance_squared(p, q) * 6000.0) * 0.7) * fade * twinkle;
                }
            }
        }
        float column = floor(p.x * 7.0);
        float roof = 0.78 + 0.14 * hash(float2(column, 1.0));
        if (uv.y > roof) {
            col = mix(col, float3(0.02, 0.01, 0.05), 0.92);
            float2 window = float2(p.x * 28.0, p.y * 30.0);
            float2 w = fract(window);
            float lit = step(0.62, hash(floor(window))) * step(0.3, w.x) * step(w.x, 0.7) * step(0.3, w.y) * step(w.y, 0.7);
            col += float3(1.0, 0.8, 0.45) * lit * 0.55 * step(roof + 0.02, uv.y);
        }
        return col;
    }

    // The Spring Festival: deep red, veins of gold, lantern light out of focus and embers rising.
    inline float3 spring(float2 p, float2 uv, float aspect, float time, float2 tilt) {
        float3 col = mix(float3(0.44, 0.03, 0.05), float3(0.16, 0.0, 0.02), uv.y);
        col += float3(1.0, 0.45, 0.1) * exp(-distance_squared(p, float2(aspect * 0.75, 0.35)) * 2.5) * 0.25;
        float n = fbm(p * 2.2 + float2(time * 0.03, -time * 0.02) + tilt * 0.05);
        float f = fract(n * 5.0);
        float vein = smoothstep(0.07, 0.0, min(f, 1.0 - f)) * smoothstep(0.35, 0.6, noise(p * 3.0 + 4.0));
        col += float3(1.0, 0.78, 0.35) * vein * 0.22;
        for (int i = 0; i < 6; i++) {
            float fi = float(i);
            float h = hash(float2(fi, 2.3));
            float y = fract(h - time * 0.015 * (0.5 + h)) * 1.5 - 0.25;
            float2 c = float2((fi + 0.5) / 6.0 * aspect + (h - 0.5) * 0.3 + tilt.x * 0.06 * h, y);
            col += float3(1.0, 0.38, 0.12) * disc(p, c, 0.12 + 0.1 * hash(float2(fi, 8.0)), 0.6) * 0.16;
        }
        float2 q = p + float2(0.0, time * 0.07);
        float2 cell = floor(q * 10.0);
        if (hash(cell) < 0.35) {
            float h = hash(cell + 1.7);
            float2 c = (cell + 0.5 + float2(0.3 * sin(time * (0.7 + h) + h * 20.0), 0.3 * (h - 0.5))) / 10.0;
            float flicker = 0.5 + 0.5 * sin(time * (5.0 + 6.0 * h) + h * 40.0);
            col += float3(1.0, 0.75, 0.3) * exp(-distance_squared(q, c) * 30000.0) * (0.5 + 0.5 * flicker) * 0.9;
        }
        return col;
    }
}

// The card's sky, `time` seconds in, shifted a little with the phone's tilt (-1...1 across the screen).
[[ stitchable ]] half4 festivalSky(float2 position, half4 color, float2 size, float time, float style, float2 tilt) {
    float2 box = max(size, float2(1.0));
    float2 uv = position / box;
    float aspect = box.x / box.y;
    float2 p = position / box.y;
    float3 col = style < 0.5 ? festival::christmas(p, uv, aspect, time, tilt)
        : style < 1.5 ? festival::newYear(p, uv, aspect, time, tilt) : festival::spring(p, uv, aspect, time, tilt);
    // Darker on the greeting's side so the lettering reads, and toward the corners.
    col *= 1.0 - 0.22 * (1.0 - smoothstep(0.0, 0.55, uv.x));
    col *= 0.85 + 0.15 * (1.0 - saturate(distance_squared(uv, float2(0.5)) * 1.6));
    return half4(half3(col), 1.0h);
}

// The weather's depth layers `first` through `last` (0 far, 2 near). `drift` is how far the wind has carried the nearest
// layer and how far it has fallen, in points; farther layers move less. Snow at Christmas (blue-white on light pages),
// gold glitter at New Year, embers at the Spring Festival. The near layer is sparse, large and out of focus.
[[ stitchable ]] half4 festivalWeather(float2 position, half4 color, float2 size, float time, float2 drift, float first,
                                       float last, float style, float dark) {
    float alpha = 0.0;
    float3 tint = float3(1.0);
    for (int l = int(first); l <= int(last); l++) {
        float fl = float(l);
        float depth = (fl + 1.0) / 3.0;
        float cell = mix(22.0, 120.0, depth * depth);
        float2 q = position - drift * mix(0.35, 1.0, depth);
        float2 index = floor(q / cell);
        float2 seed = index + fl * 31.7;
        float h = festival::hash(seed);
        float present = l == 2 ? (style < 0.5 ? 0.28 : 0.16) : (style < 0.5 ? 0.7 : 0.45);
        if (h > present) continue;
        float h2 = festival::hash(seed + 4.2), h3 = festival::hash(seed + 8.9);
        float sway = sin(time * (0.5 + h2) + h * 30.0) * 0.18;
        float2 centre = (index + float2(0.3 + 0.4 * h2 + sway, 0.2 + 0.6 * h3)) * cell;
        float radius = mix(0.9, 5.5, depth) * (0.6 + 0.6 * h3) * (style < 0.5 ? 1.0 : 0.6);
        float soft = l == 2 ? 0.9 : 0.55;
        float a = 1.0 - smoothstep(radius * (1.0 - soft), radius, distance(q, centre));
        float opacity = l == 2 ? 0.6 : mix(0.5, 0.85, depth);
        float3 layerTint;
        if (style < 0.5) {
            layerTint = dark > 0.5 ? float3(1.0) : float3(0.62, 0.76, 0.95);
            opacity *= dark > 0.5 ? 1.0 : 1.15;
        } else {
            float sparkle = 0.5 + 0.5 * sin(time * (3.0 + 5.0 * h2) + h * 50.0);
            opacity *= 0.3 + 0.7 * sparkle * sparkle * sparkle;
            layerTint = style < 1.5 ? mix(float3(1.0, 0.82, 0.40), float3(1.0, 0.96, 0.88), h3)
                                    : mix(float3(1.0, 0.50, 0.15), float3(1.0, 0.84, 0.40), h2);
        }
        float value = saturate(a * opacity);
        if (value > alpha) { alpha = value; tint = layerTint; }
    }
    return half4(half3(tint * alpha), half(alpha));
}

// The greeting in polished metal: bright above a horizon line and darker below, as chrome and gold reflect a sky and
// ground, with a faint brushed grain and a band of light at `light` (along x + 0.35 y, in fractions of the text) running
// across. Gold, or champagne at New Year.
[[ stitchable ]] half4 festivalFoil(float2 position, half4 color, float2 size, float light, float style) {
    if (color.a <= 0.0h) return color;
    float2 uv = position / max(size, float2(1.0));
    bool champagne = style > 0.5 && style < 1.5;
    float3 hi = champagne ? float3(1.0, 0.98, 0.93) : float3(1.0, 0.95, 0.72);
    float3 mid = champagne ? float3(0.86, 0.80, 0.72) : float3(0.97, 0.73, 0.27);
    float3 lo = champagne ? float3(0.40, 0.34, 0.33) : float3(0.47, 0.26, 0.04);
    float3 c = uv.y < 0.52 ? mix(hi, mid, smoothstep(0.0, 0.52, uv.y)) : mix(lo, mid, smoothstep(0.52, 1.0, uv.y));
    c *= 0.93 + 0.12 * festival::noise(float2(position.x * 0.6, position.y * 9.0));
    float s = uv.x + uv.y * 0.35 - light;
    c += float3(1.0, 0.97, 0.88) * exp(-s * s / 0.006) * 0.85;
    return half4(half3(c) * color.a, color.a);
}

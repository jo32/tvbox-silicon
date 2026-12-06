#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// The glass's filter and its rim lens in one pass (App/LiquidGlass.swift). The layer is the scene under the surface, already
// blurred; positions are in points. Only a rim `rim` wide bends: a point `d` from the edge shows the scene
// 1.1 × rim × (1 − d / rim)^2.6 further in, hard at the edge, where the scene folds back on itself, and nothing at the rim's
// inner edge. Red bends `split` further and blue `split` less, which splits the bend into colours.
// `ripples` holds the clicks' water ripples, three floats each (x, y, seconds since the click): a ring running out from
// the click that bends the scene across it, bulging like a bubble at first, and fading out over `rippleLife`.

namespace liquidglass {
    // Signed distance to the surface's rounded rectangle (circular corners, as the view draws it), negative inside.
    inline float box(float2 p, float2 size, float radius) {
        float2 middle = size * 0.5;
        float2 q = abs(p - middle) - (middle - radius);
        return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
    }

    // The colour steps: saturation kept around the pixel's own luminance, then brightness as a multiply.
    inline half3 grade(half3 rgb, float saturation, float brightness) {
        half luma = dot(rgb, half3(0.2126h, 0.7152h, 0.0722h));
        return clamp(mix(half3(luma), rgb, half(saturation)) * half(brightness), 0.0h, 1.0h);
    }
}

namespace liquidglass {
    constant float rippleLife = 1.4, rippleSpeed = 420.0, rippleWidth = 44.0, rippleDepth = 46.0;

    // How far the ripples move this point, and how much they light it.
    inline float2 ripple(float2 position, device const float *ripples, int count, thread float &glow) {
        float2 offset = float2(0.0);
        for (int i = 0; i + 2 < count; i += 3) {
            float2 centre = float2(ripples[i], ripples[i + 1]);
            float age = ripples[i + 2];
            if (age < 0.0 || age >= rippleLife) continue;
            float fade = pow(1.0 - age / rippleLife, 2.0);
            float2 away = position - centre;
            float distance = length(away);
            float band = (distance - age * rippleSpeed) / rippleWidth;
            float crest = exp(-band * band * 1.2);
            offset += (distance > 0.001 ? away / distance : float2(0.0)) * sin(band * 3.14159) * crest * fade * rippleDepth;
            glow += exp(-band * band * 2.0) * fade;
        }
        return offset;
    }
}

[[ stitchable ]] half4 liquidGlass(float2 position, SwiftUI::Layer layer, float2 size, float radius, float rim, float split,
                                   float saturation, float brightness, device const float *ripples, int count) {
    float glow = 0.0;
    float2 wave = liquidglass::ripple(position, ripples, count, glow);
    half lift = half(min(glow, 1.0) * 0.07);
    float d = -liquidglass::box(position, size, radius);
    if (rim < 1.0 || d >= rim || d < 0.0) {
        half4 plain = layer.sample(position - wave);
        return half4(min(liquidglass::grade(plain.rgb, saturation, brightness) + lift, 1.0h), plain.a);
    }
    // Inward: against the distance's gradient.
    const float e = 0.5;
    float2 gradient = float2(liquidglass::box(position + float2(e, 0), size, radius) - liquidglass::box(position - float2(e, 0), size, radius),
                             liquidglass::box(position + float2(0, e), size, radius) - liquidglass::box(position - float2(0, e), size, radius));
    float2 inward = -normalize(gradient + float2(1e-5, 1e-5));
    float pull = 1.1 * rim * pow(1.0 - d / rim, 2.6);
    // Wide rims over busy scenes turn to haze in the corners: half the split there.
    float2 q = abs(position - size * 0.5) - (size * 0.5 - radius);
    float spread = (q.x > 0.0 && q.y > 0.0) ? split * 0.5 : split;
    half4 green = layer.sample(position - wave + inward * pull);
    half red = layer.sample(position - wave + inward * pull * (1.0 + spread)).r;
    half blue = layer.sample(position - wave + inward * pull * (1.0 - spread)).b;
    return half4(min(liquidglass::grade(half3(red, green.g, blue), saturation, brightness) + lift, 1.0h), green.a);
}

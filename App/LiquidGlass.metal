#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// The glass's filter and its rim lens in one pass (App/LiquidGlass.swift). The layer is the scene under the surface, already
// blurred; positions are in points. Only a rim `rim` wide bends: a point `d` from the edge shows the scene
// 1.1 × rim × (1 − d / rim)^2.6 further in, hard at the edge, where the scene folds back on itself, and nothing at the rim's
// inner edge. Red bends `split` further and blue `split` less, which splits the bend into colours.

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

[[ stitchable ]] half4 liquidGlass(float2 position, SwiftUI::Layer layer, float2 size, float radius, float rim, float split,
                                   float saturation, float brightness) {
    float d = -liquidglass::box(position, size, radius);
    if (rim < 1.0 || d >= rim || d < 0.0) {
        half4 plain = layer.sample(position);
        return half4(liquidglass::grade(plain.rgb, saturation, brightness), plain.a);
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
    half4 green = layer.sample(position + inward * pull);
    half red = layer.sample(position + inward * pull * (1.0 + spread)).r;
    half blue = layer.sample(position + inward * pull * (1.0 - spread)).b;
    return half4(liquidglass::grade(half3(red, green.g, blue), saturation, brightness), green.a);
}

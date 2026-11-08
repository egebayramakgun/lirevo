// SPDX-License-Identifier: GPL-3.0-or-later
//
// M0-S6 — Fisheye lens. Aynı lens fonksiyonu iki yolda kullanılır:
//  A) SwiftUI `distortionEffect` ([[stitchable]] `lens`)
//  B) Saf Metal: tek geçişte lens + atlas örnekleme (`fisheyeVertex` / `fisheyeFragment`)

#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

/// Dışbükey lens: merkezdeki içerik büyür. Çıktı, `position` için örneklenecek kaynak konum.
static float2 lensSource(float2 position, float2 center, float radius, float power) {
    float2 d = position - center;
    float dist = length(d) / radius;
    if (dist >= 1.0 || dist <= 0.0) { return position; }
    float scaled = dist * (1.0 - power * (1.0 - dist * dist));
    return center + d * (scaled / dist);
}

// A) SwiftUI: maxSampleOffset = radius × power × 0.4 (en büyük kayma 1/√3 yarıçapta).
[[ stitchable ]] float2 lens(float2 position, float2 size, float radius, float power) {
    return lensSource(position, size * 0.5, radius, power);
}

// B) Saf Metal
struct FisheyeUniforms {
    float2 viewSize;      // piksel
    float2 atlasSize;     // piksel
    float2 textOrigin;    // atlasın görünümdeki sol kenarı (x) ; y kullanılmaz
    float scroll;         // görünüm merkezine denk gelen atlas y'si (piksel)
    float lineHeight;     // piksel
    float radius;
    float power;
    float activeLine;
    float fillX;          // aktif satırda bu atlas x'ine kadar vurgu rengi
    float transparent;    // 1 ise arka plan saydam (masaüstü katmanı)
    float4 background;
    float4 lyric;
    float4 highlight;
    float4 secondary;
};

struct VOut { float4 position [[position]]; };

vertex VOut fisheyeVertex(uint vid [[vertex_id]]) {
    // Tam ekran üçgen
    float2 p = float2((vid << 1) & 2, vid & 2);
    VOut out;
    out.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
    return out;
}

fragment float4 fisheyeFragment(VOut in [[stage_in]],
                                constant FisheyeUniforms &u [[buffer(0)]],
                                texture2d<float> atlas [[texture(0)]]) {
    constexpr sampler s(address::clamp_to_zero, filter::linear);
    float2 q = lensSource(in.position.xy, u.viewSize * 0.5, u.radius, u.power);
    float2 a = float2(q.x - u.textOrigin.x, q.y - u.viewSize.y * 0.5 + u.scroll);
    float coverage = 0.0;
    if (a.x >= 0.0 && a.y >= 0.0 && a.x < u.atlasSize.x && a.y < u.atlasSize.y) {
        coverage = atlas.sample(s, a / u.atlasSize).r;
    }
    float line = floor(a.y / u.lineHeight);
    float4 color;
    if (line < u.activeLine) {
        color = float4(u.lyric.rgb, u.lyric.a * 0.9);
    } else if (line > u.activeLine) {
        color = float4(u.secondary.rgb, u.secondary.a * 0.45);
    } else {
        color = a.x <= u.fillX ? u.highlight : u.lyric;
    }
    float alpha = color.a * coverage;
    if (u.transparent > 0.5) {
        return float4(color.rgb * alpha, alpha);   // önceden çarpılmış alfa
    }
    return float4(mix(u.background.rgb, color.rgb, alpha), 1.0);
}

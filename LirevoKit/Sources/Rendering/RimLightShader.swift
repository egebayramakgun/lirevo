// SPDX-License-Identifier: GPL-3.0-or-later

/// Çerçeve ışığı shader'ı (MSL). Kullanıcı kararı "karma" (docs/trd.md §1): saf Metal shader'lar Swift metni olarak
/// durur ve çalışma zamanında bir kez derlenir; `swift test` ve CI'da Metal Toolchain gerekmez.
///
/// Her şerit kendi pikselini ekran koordinatına çevirir (`stripOrigin + piksel / ölçek`), böylece şeritler kesintisiz
/// birleşir. Işık yuvarlak köşeli ekran kenarından içeri: kalınlık içinde tam, sonra `exp(-d / falloff)`.
enum RimLightShader {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct RimUniforms {
        float2 screenSize;
        float2 stripOrigin;
        float scale;
        float cornerRadius;
        float thickness;
        float falloff;
        float intensity;
        float time;
        float flowPeriod;
        float stops;
        float ratio;
        float pad0;
        float pad1;
        float pad2;
        float4 colorA;
        float4 colorB;
    };

    struct VOut { float4 position [[position]]; };

    vertex VOut rimVertex(uint vid [[vertex_id]]) {
        float2 p = float2((vid << 1) & 2, vid & 2);
        VOut out;
        out.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
        return out;
    }

    // Yuvarlak dikdörtgen işaretli uzaklık (içeride negatif).
    static float roundedRectSDF(float2 p, float2 halfSize, float r) {
        float2 q = abs(p) - (halfSize - r);
        return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
    }

    fragment float4 rimFragment(VOut in [[stage_in]], constant RimUniforms &u [[buffer(0)]]) {
        float2 p = u.stripOrigin + in.position.xy / u.scale;
        float2 center = u.screenSize * 0.5;
        float r = min(u.cornerRadius, min(center.x, center.y));
        float d = -roundedRectSDF(p - center, center, r);   // kenardan içeri uzaklık (pt)
        if (d < 0.0) { return float4(0.0); }
        float edge = clamp(d * u.scale, 0.0, 1.0);           // köşede 1 piksellik kenar yumuşatma
        float light = d <= u.thickness ? 1.0 : exp(-(d - u.thickness) / u.falloff);

        // Kenar boyunca konum (saat yönü; y aşağı olduğu için atan2 saat yönünde artar) + akış.
        float2 v = p - center;
        float t = atan2(v.y * center.x, v.x * center.y) / (2.0 * M_PI_F);
        t = t + u.time / u.flowPeriod;
        float w = 0.5 - 0.5 * cos(2.0 * M_PI_F * u.stops * t);
        float exponent = max(0.1, u.ratio) / max(0.1, 1.0 - u.ratio);
        w = pow(w, exponent);
        float3 color = mix(u.colorA.rgb, u.colorB.rgb, w);

        float alpha = clamp(light * u.intensity * edge, 0.0, 1.0);
        return float4(color * alpha, alpha);
    }
    """
}

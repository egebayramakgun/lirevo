// SPDX-License-Identifier: GPL-3.0-or-later

/// Çerçeve ışığı shader'ı (MSL). Kullanıcı kararı "karma" (docs/trd.md §1): saf Metal shader'lar Swift metni olarak
/// durur ve çalışma zamanında bir kez derlenir; `swift test` ve CI'da Metal Toolchain gerekmez.
///
/// Her şerit kendi pikselini ekran koordinatına çevirir (`stripOrigin + piksel / ölçek`), böylece şeritler kesintisiz
/// birleşir. Işık yuvarlak köşeli ekran kenarından içeri: kalınlık içinde tam, sonra `exp(-d / falloff)`.
///
/// Renk **gama (sRGB) uzayında** üretilir ve alfayla öyle çarpılır; katman `bgra8Unorm`. (İlk sürüm doğrusal rengi
/// `bgra8Unorm_srgb`'ye yazıyordu: önceden çarpılmış küçük değerler sRGB eğrisiyle büyüyüp sönük parıltıyı geniş ve
/// neredeyse opak gösteriyordu; şerit sınırında kesinti görünüyordu. docs/manual_tests/M4.md.)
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
        float bandEnd;
        float pad1;
        float pad2;
        float4 colorA;
        float4 colorB;
        float4 notch;        // x, y, w, h (pt, y aşağı); w = 0 ise notch yok
        float4 notchParams;  // mod (1 sar, 2 atla), boşluk, köşe yarıçapı, -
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

    // Tek kenardan ışık: kalınlık içinde tam, sonra üstel düşüş; şerit sınırına (bandEnd) yaklaşırken yumuşakça 0.
    static float edgeLight(float d, constant RimUniforms &u) {
        float l = d <= u.thickness ? 1.0 : exp(-(d - u.thickness) / u.falloff);
        return l * (1.0 - smoothstep(u.bandEnd * 0.7, u.bandEnd, d));
    }

    static float3 srgbEncode(float3 c) {
        c = clamp(c, 0.0, 1.0);
        return select(1.055 * pow(c, 1.0 / 2.4) - 0.055, c * 12.92, c <= 0.0031308);
    }

    fragment float4 rimFragment(VOut in [[stage_in]], constant RimUniforms &u [[buffer(0)]]) {
        float2 p = u.stripOrigin + in.position.xy / u.scale;
        float2 center = u.screenSize * 0.5;
        float r = min(u.cornerRadius, min(center.x, center.y));
        float sdf = -roundedRectSDF(p - center, center, r);  // ekranın yuvarlak köşeleri dışı < 0
        if (sdf < 0.0) { return float4(0.0); }
        float edge = clamp(sdf * u.scale, 0.0, 1.0);          // köşede 1 piksellik kenar yumuşatma
        // Yatay ve dikey kenarların ışığı yumuşak birleşim (1 − (1−a)(1−b)): köşede çapraz "çerçeve" çizgisi olmaz.
        float dx = min(p.x, u.screenSize.x - p.x);
        float dy = min(p.y, u.screenSize.y - p.y);
        float lx = edgeLight(dx, u), ly = edgeLight(dy, u);
        float light = lx + ly - lx * ly;

        if (u.notch.z > 0.0) {
            float mode = u.notchParams.x, gap = u.notchParams.y, nr = u.notchParams.z;
            if (mode < 1.5) {
                // Sar: notch (+boşluk) içi karanlık; notch kenarı ekran kenarı gibi parlar.
                // Üst köşeler ekranın dışına uzatılır, yalnız alt köşeler yuvarlak.
                float2 nMin = float2(u.notch.x - gap, -1000.0);
                float2 nMax = float2(u.notch.x + u.notch.z + gap, u.notch.y + u.notch.w + gap);
                float2 nCenter = (nMin + nMax) * 0.5, nHalf = (nMax - nMin) * 0.5;
                float dn = roundedRectSDF(p - nCenter, nHalf, nr + gap);
                if (dn < 0.0) { return float4(0.0); }
                float notchEdge = clamp(dn * u.scale, 0.0, 1.0);
                float ln = edgeLight(dn, u);
                light = 1.0 - (1.0 - light) * (1.0 - ln);
                light *= notchEdge;
            } else {
                // Atla: üst kenarın ışığı notch'un yatay aralığında yumuşak kenarla kesilir.
                float soft = 12.0;
                float inside = smoothstep(u.notch.x - soft, u.notch.x, p.x) * (1.0 - smoothstep(u.notch.x + u.notch.z, u.notch.x + u.notch.z + soft, p.x));
                float lyCut = ly * (1.0 - inside);
                light = lx + lyCut - lx * lyCut;
            }
        }

        // Kenar boyunca konum (saat yönü; y aşağı olduğu için atan2 saat yönünde artar) + akış.
        float2 v = p - center;
        float t = atan2(v.y * center.x, v.x * center.y) / (2.0 * M_PI_F);
        t = t + u.time / u.flowPeriod;
        float w = 0.5 - 0.5 * cos(2.0 * M_PI_F * u.stops * t);
        float exponent = max(0.1, u.ratio) / max(0.1, 1.0 - u.ratio);
        w = pow(w, exponent);
        float3 color = srgbEncode(mix(u.colorA.rgb, u.colorB.rgb, w));   // doğrusal karışım, gama çıktı

        float alpha = clamp(light * u.intensity * edge, 0.0, 1.0);
        return float4(color * alpha, alpha);                              // gama uzayında önceden çarpılmış
    }
    """
}

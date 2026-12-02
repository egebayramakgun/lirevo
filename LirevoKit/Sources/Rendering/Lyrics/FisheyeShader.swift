// SPDX-License-Identifier: GPL-3.0-or-later

/// Fisheye söz stilinin Metal shader'ları (M5-T10). Çalışma zamanında bir kez derlenir (docs/trd.md §1 shader yerleşimi:
/// saf Metal shader'lar `Rendering` paketinde Swift metni; `swift test` Metal Toolchain istemez).
///
/// - `fisheyeLine`: satır başına bir dörtgen. Dörtgen satırın lensten sonra kaplayabileceği bölgeyi örter; parça
///   shader'ı çıktı noktasını lensle kaynak noktasına çevirir ve satır dokusunu orada örnekler. Satırlar kaynakta
///   üst üste binmediği için her piksel en çok bir satırdan renk alır; tam ekran ara doku yoktur.
/// - `fisheyeScrim`: metnin arkasındaki koyu, kenarda saydam eliptik zemin.
///
/// Renkler gama (sRGB) uzayında, çıktı önceden çarpılmış alfa.
enum FisheyeShader {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct FrameUniforms {
        float2 viewSize;     // piksel
        float2 lensRadius;   // eliptik lensin yarıçapları (piksel); 0: lens kapalı
        float lensPower;
        float scrimOpacity;
        float pad0;
        float pad1;
    };

    struct LineUniforms {
        float2 center;       // görünümde piksel (sol üst başlangıç)
        float2 size;         // görünümde piksel
        float2 textureSize;  // doku pikseli
        float expand;        // lensin en büyük kayması (piksel): dörtgen bu kadar büyütülür
        float opacity;
        float state;         // 0 geçmiş, 1 gelecek, 2 aktif
        float rowTop;        // doku pikseli
        float rowHeight;     // doku pikseli
        float activeRow;
        float wordStart;     // aktif kelimenin sol kenarı (doku pikseli)
        float fillX;         // dolgunun ulaştığı x (doku pikseli)
        float feather;       // dolgu kenarının yumuşaklığı (doku pikseli)
        float pad0;
        float4 lyric;
        float4 highlight;
        float4 secondary;
    };

    struct LineOut {
        float4 position [[position]];
        float2 viewPoint;
    };

    /// Eliptik dışbükey lens: çıktı noktası için örneklenecek kaynak nokta. Elips içinde içerik büyür (merkezde
    /// 1 / (1 − power)), kenarda kesintisiz 1. Yatay yarıçap yazı sütununu kaplar; dairesel lens sütundan dar
    /// kalınca satır ortasında sert bir şişkinlik yapıp kelimeleri yamultuyordu.
    static float2 lensSource(float2 p, float2 center, float2 radius, float power) {
        if (radius.x <= 0.0 || radius.y <= 0.0) { return p; }
        float2 d = p - center;
        float r = length(d / radius);
        if (r <= 0.0 || r >= 1.0) { return p; }
        float sampled = r * (1.0 - power * (1.0 - r * r));
        return center + d * (sampled / r);
    }

    vertex LineOut fisheyeLineVertex(uint vid [[vertex_id]],
                                     constant FrameUniforms &frame [[buffer(0)]],
                                     constant LineUniforms &line [[buffer(1)]]) {
        float2 corner = float2(vid & 1, (vid >> 1) & 1);
        float2 half_ = line.size * 0.5 + line.expand;
        float2 p = clamp(line.center - half_ + corner * half_ * 2.0, float2(0.0), frame.viewSize);
        LineOut out;
        out.position = float4(p.x / frame.viewSize.x * 2.0 - 1.0, 1.0 - p.y / frame.viewSize.y * 2.0, 0.0, 1.0);
        out.viewPoint = p;
        return out;
    }

    fragment float4 fisheyeLineFragment(LineOut in [[stage_in]],
                                        constant FrameUniforms &frame [[buffer(0)]],
                                        constant LineUniforms &line [[buffer(1)]],
                                        texture2d<float> coverage [[texture(0)]]) {
        constexpr sampler s(address::clamp_to_zero, filter::linear, mip_filter::linear);
        float2 q = lensSource(in.viewPoint, frame.viewSize * 0.5, frame.lensRadius, frame.lensPower);
        float2 uv = (q - (line.center - line.size * 0.5)) / line.size;
        if (any(uv < 0.0) || any(uv > 1.0)) { discard_fragment(); }
        float a = coverage.sample(s, uv).r;
        if (a <= 0.0) { discard_fragment(); }

        float2 t = uv * line.textureSize;
        float4 color;
        if (line.state < 0.5) {
            color = float4(line.lyric.rgb, line.lyric.a * 0.9);
        } else if (line.state < 1.5) {
            color = line.secondary;
        } else {
            float row = floor((t.y - line.rowTop) / line.rowHeight);
            if (row < line.activeRow) {
                color = line.lyric;
            } else if (row > line.activeRow) {
                color = line.secondary;
            } else if (t.x < line.wordStart) {
                color = line.lyric;
            } else {
                float f = line.feather * 0.5;
                float lit = 1.0 - smoothstep(line.fillX - f, line.fillX + f, t.x);
                color = mix(line.secondary, line.highlight, lit);
            }
        }
        float alpha = a * color.a * line.opacity;
        return float4(color.rgb * alpha, alpha);
    }

    struct ScrimOut {
        float4 position [[position]];
        float2 viewPoint;
    };

    vertex ScrimOut fisheyeScrimVertex(uint vid [[vertex_id]], constant FrameUniforms &frame [[buffer(0)]]) {
        float2 corner = float2(vid & 1, (vid >> 1) & 1);
        ScrimOut out;
        out.position = float4(corner.x * 2.0 - 1.0, 1.0 - corner.y * 2.0, 0.0, 1.0);
        out.viewPoint = corner * frame.viewSize;
        return out;
    }

    /// Visual stildeki `Scrim` ile aynı duraklar: merkez opaklık, %55'te %60'ı, kenarda 0.
    fragment float4 fisheyeScrimFragment(ScrimOut in [[stage_in]], constant FrameUniforms &frame [[buffer(0)]]) {
        float2 d = (in.viewPoint - frame.viewSize * 0.5) / (frame.viewSize * 0.5);
        float r = length(d);
        float k = r < 0.55 ? mix(1.0, 0.6, r / 0.55) : mix(0.6, 0.0, saturate((r - 0.55) / 0.45));
        float alpha = frame.scrimOpacity * k;
        return float4(0.0, 0.0, 0.0, alpha);
    }
    """
}

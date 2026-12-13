// SPDX-License-Identifier: GPL-3.0-or-later

/// Metal ile çizilen söz stillerinin shader'ları: Fisheye (M5-T10), Ship (M5-T11) ve Fisheye Visual simgeleri (M5-T12). Çalışma zamanında bir kez derlenir
/// (docs/trd.md §1 shader yerleşimi: saf Metal shader'lar `Rendering` paketinde Swift metni; `swift test` Metal
/// Toolchain istemez).
///
/// - Satır başına bir dörtgen; satır dokusu (alfa kaplama) bir kez üretilir, renk ve dolgu burada uygulanır.
/// - Fisheye (`fisheyeLine*`): dörtgen satırın lensten sonra kaplayabileceği bölgeyi örter; parça shader'ı çıktı
///   noktasını lensle kaynağa çevirip dokuyu orada örnekler. Tam ekran ara doku yoktur.
/// - Ship (`shipLine*`): satırlar eğik bir duvar düzleminde; köşe shader'ı duvarı X ekseninde eğip Y ekseninde
///   sallar ve perspektifle yansıtır. Aktif kelime 1,06 ölçekte, altında dokunun bulanık mip düzeyinden parıltı.
/// - `lyricsScrim`: metnin arkasındaki koyu, kenarda saydam eliptik zemin.
///
/// Renkler gama (sRGB) uzayında, çıktı önceden çarpılmış alfa.
enum LyricsMetalShader {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct FrameUniforms {
        float2 viewSize;     // piksel
        float2 lensRadius;   // Fisheye: eliptik lensin yarıçapları (piksel); 0: lens kapalı
        float lensPower;
        float scrimOpacity;
        float tilt;          // Ship: duvarın X ekseni eğimi (radyan; üst kenar uzağa)
        float yaw;           // Ship: Y ekseni sallanması (radyan)
        float cameraDistance;// Ship: kameranın duvara uzaklığı (piksel)
        float pad0;
        float pad1;
        float pad2;
    };

    struct LineUniforms {
        float2 center;       // görünümde piksel (sol üst başlangıç); Ship'te duvar düzleminde
        float2 size;         // görünümde piksel
        float2 textureSize;  // doku pikseli
        float expand;        // Fisheye: lensin en büyük kayması (piksel); Ship: aktif kelime büyümesi payı
        float opacity;
        float state;         // 0 geçmiş, 1 gelecek, 2 aktif
        float rowTop;        // doku pikseli
        float rowHeight;     // doku pikseli
        float activeRow;
        float wordStart;     // aktif kelimenin sol kenarı (doku pikseli)
        float fillX;         // dolgunun ulaştığı x (doku pikseli)
        float feather;       // dolgu kenarının yumuşaklığı (doku pikseli)
        float wordEnd;       // aktif kelimenin sağ kenarı (doku pikseli)
        float wordScale;     // aktif kelime ölçeği (Ship 1,06; diğerleri 1)
        float glow;          // aktif kelime parıltısı 0…1
        float pastAlpha;     // geçmiş satır/kelime opaklığı
        float futureAlpha;   // gelecek satır/kelime opaklığı
        float4 lyric;
        float4 highlight;
        float4 secondary;
    };

    struct LineOut {
        float4 position [[position]];
        float2 viewPoint;    // Fisheye: görünümde piksel
        float2 uv;           // Ship: dokuda 0…1
    };

    constexpr sampler coverageSampler(address::clamp_to_zero, filter::linear, mip_filter::linear);

    /// Doku pikselindeki (t) kaplamaya göre renk: geçmiş, gelecek ya da aktif satırda kelime kelime dolgu. Aktif
    /// kelime `wordScale` ile kelimenin ortasından büyütülür; altında bulanık mip düzeyinden parıltı.
    static float4 shadeLine(constant LineUniforms &line, texture2d<float> coverage, float2 t) {
        float2 size = line.textureSize;
        float row = floor((t.y - line.rowTop) / line.rowHeight);
        bool inActiveRow = line.state > 1.5 && row == line.activeRow;
        // Aktif kelimenin (büyütülmüş) kutusundaysa örnekleme noktası kelime ortasına doğru küçültülür.
        float2 sampleT = t;
        float glowMask = 0.0;
        if (inActiveRow && line.glow > 0.0) {
            // Parıltı bölgesi: kelime kutusu + yarım sıra pay, kenara doğru yumuşak (kutuyla kırpılmış leke olmasın).
            float2 wordCenter = float2((line.wordStart + line.wordEnd) * 0.5, line.rowTop + (row + 0.5) * line.rowHeight);
            float2 halfSize = float2((line.wordEnd - line.wordStart) * 0.5, line.rowHeight * 0.5);
            float2 outside = max(abs(t - wordCenter) - halfSize, float2(0.0));
            glowMask = 1.0 - smoothstep(0.0, line.rowHeight * 0.5, length(outside));
        }
        if (inActiveRow && line.wordScale > 1.0) {
            float2 wordCenter = float2((line.wordStart + line.wordEnd) * 0.5, line.rowTop + (row + 0.5) * line.rowHeight);
            float2 halfSize = float2((line.wordEnd - line.wordStart) * 0.5, line.rowHeight * 0.5) * line.wordScale;
            if (all(abs(t - wordCenter) <= halfSize)) {
                sampleT = wordCenter + (t - wordCenter) / line.wordScale;
            }
        }
        float a = coverage.sample(coverageSampler, sampleT / size).r;

        float4 color;
        float lit = 0.0;                 // aktif kelimenin dolmuş kısmı (parıltı yalnız orada)
        if (line.state < 0.5) {
            color = float4(line.lyric.rgb, line.lyric.a * line.pastAlpha);
        } else if (line.state < 1.5) {
            color = float4(line.secondary.rgb, line.secondary.a * line.futureAlpha);
        } else if (row < line.activeRow) {
            color = float4(line.lyric.rgb, line.lyric.a * line.pastAlpha);
        } else if (row > line.activeRow) {
            color = float4(line.secondary.rgb, line.secondary.a * line.futureAlpha);
        } else if (sampleT.x < line.wordStart) {
            color = float4(line.lyric.rgb, line.lyric.a * line.pastAlpha);
        } else {
            float f = line.feather * 0.5;
            lit = 1.0 - smoothstep(line.fillX - f, line.fillX + f, sampleT.x);
            float4 future = float4(line.secondary.rgb, line.secondary.a * line.futureAlpha);
            color = mix(future, line.highlight, lit);
        }
        float alpha = a * color.a * line.opacity;
        float4 result = float4(color.rgb * alpha, alpha);

        // Parıltı: aktif kelimenin bulanık (mip 4) kaplaması, metnin altında vurgu renginde.
        if (glowMask > 0.0 && lit > 0.0) {
            float g = coverage.sample(coverageSampler, sampleT / size, level(4.0)).r * line.glow * glowMask * lit * line.opacity;
            float glowAlpha = g * (1.0 - alpha);
            result += float4(line.highlight.rgb * glowAlpha, glowAlpha);
        }
        return result;
    }

    /// Pencerenin üst ve alt kenarına yaklaşan satırlar yumuşakça söner (kenarda kesik satır görünmesin).
    static float edgeFade(float y, float height) {
        float band = height * 0.12;
        return smoothstep(0.0, band, min(y, height - y));
    }

    // MARK: Fisheye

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
        out.uv = float2(0.0);
        return out;
    }

    fragment float4 fisheyeLineFragment(LineOut in [[stage_in]],
                                        constant FrameUniforms &frame [[buffer(0)]],
                                        constant LineUniforms &line [[buffer(1)]],
                                        texture2d<float> coverage [[texture(0)]]) {
        float2 q = lensSource(in.viewPoint, frame.viewSize * 0.5, frame.lensRadius, frame.lensPower);
        float2 uv = (q - (line.center - line.size * 0.5)) / line.size;
        if (any(uv < 0.0) || any(uv > 1.0)) { discard_fragment(); }
        float4 color = shadeLine(line, coverage, uv * line.textureSize) * edgeFade(in.position.y, frame.viewSize.y);
        if (color.a <= 0.0) { discard_fragment(); }
        return color;
    }

    // MARK: Fisheye Visual simgeleri

    struct IconUniforms {
        float2 center;       // görünümde piksel
        float2 size;         // görünümde piksel (ölçek 1'de)
        float expand;        // lensin en büyük kayması (piksel)
        float opacity;
        float scale;         // pop ölçeği
        float isTemplate;    // 1: SF Symbol şablonu (tint ile renklenir), 0: emoji
        float4 tint;
    };

    vertex LineOut fisheyeIconVertex(uint vid [[vertex_id]],
                                     constant FrameUniforms &frame [[buffer(0)]],
                                     constant IconUniforms &icon [[buffer(1)]]) {
        float2 corner = float2(vid & 1, (vid >> 1) & 1);
        float2 half_ = icon.size * icon.scale * 0.5 + icon.expand;
        float2 p = clamp(icon.center - half_ + corner * half_ * 2.0, float2(0.0), frame.viewSize);
        LineOut out;
        out.position = float4(p.x / frame.viewSize.x * 2.0 - 1.0, 1.0 - p.y / frame.viewSize.y * 2.0, 0.0, 1.0);
        out.viewPoint = p;
        out.uv = float2(0.0);
        return out;
    }

    fragment float4 fisheyeIconFragment(LineOut in [[stage_in]],
                                        constant FrameUniforms &frame [[buffer(0)]],
                                        constant IconUniforms &icon [[buffer(1)]],
                                        texture2d<float> image [[texture(0)]]) {
        float2 q = lensSource(in.viewPoint, frame.viewSize * 0.5, frame.lensRadius, frame.lensPower);
        float2 size = icon.size * icon.scale;
        float2 uv = (q - (icon.center - size * 0.5)) / size;
        if (any(uv < 0.0) || any(uv > 1.0)) { discard_fragment(); }
        float4 c = image.sample(coverageSampler, uv);         // önceden çarpılmış
        float4 color = icon.isTemplate > 0.5 ? float4(icon.tint.rgb * c.a, c.a) : c;
        color *= icon.opacity * edgeFade(in.position.y, frame.viewSize.y);
        if (color.a <= 0.0) { discard_fragment(); }
        return color;
    }

    // MARK: Ship

    /// Duvar düzlemindeki nokta (görünüm merkezine göre piksel, y aşağı) → kırpma uzayı. Duvar X ekseninde `tilt`
    /// kadar geriye yatar (üst kenar uzağa), Y ekseninde `yaw` kadar döner; kamera `cameraDistance` uzakta.
    static float4 shipProject(float2 p, constant FrameUniforms &frame) {
        float y = -p.y;                                  // y yukarı
        float z = y * sin(frame.tilt);                   // üst uzakta (z > 0)
        float yt = y * cos(frame.tilt);
        float x = p.x * cos(frame.yaw) + z * sin(frame.yaw);
        float zt = -p.x * sin(frame.yaw) + z * cos(frame.yaw);
        float d = frame.cameraDistance;
        float w = (d + zt) / d;
        return float4(x / (frame.viewSize.x * 0.5), yt / (frame.viewSize.y * 0.5), 0.0, w);
    }

    vertex LineOut shipLineVertex(uint vid [[vertex_id]],
                                  constant FrameUniforms &frame [[buffer(0)]],
                                  constant LineUniforms &line [[buffer(1)]]) {
        float2 corner = float2(vid & 1, (vid >> 1) & 1);
        // Aktif kelime büyüyünce taşmasın diye dörtgen `expand` kadar geniş; uv bu paya göre uzatılır.
        float2 grow = float2(line.expand) / line.size;
        float2 uv = -grow + corner * (1.0 + grow * 2.0);
        float2 p = line.center - frame.viewSize * 0.5 + (uv - 0.5) * line.size;
        LineOut out;
        out.position = shipProject(p, frame);
        out.viewPoint = float2(0.0);
        out.uv = uv;
        return out;
    }

    /// Ship simgeleri (M7, Fisheye Visual kaldırılınca): satırla aynı duvar düzleminde, satır sonundaki yuvada.
    vertex LineOut shipIconVertex(uint vid [[vertex_id]],
                                  constant FrameUniforms &frame [[buffer(0)]],
                                  constant IconUniforms &icon [[buffer(1)]]) {
        float2 corner = float2(vid & 1, (vid >> 1) & 1);
        float2 size = icon.size * icon.scale;
        float2 p = icon.center - frame.viewSize * 0.5 + (corner - 0.5) * size;
        LineOut out;
        out.position = shipProject(p, frame);
        out.viewPoint = float2(0.0);
        out.uv = corner;
        return out;
    }

    fragment float4 shipIconFragment(LineOut in [[stage_in]],
                                     constant FrameUniforms &frame [[buffer(0)]],
                                     constant IconUniforms &icon [[buffer(1)]],
                                     texture2d<float> image [[texture(0)]]) {
        float4 c = image.sample(coverageSampler, in.uv);
        float4 color = icon.isTemplate > 0.5 ? float4(icon.tint.rgb * c.a, c.a) : c;
        color *= icon.opacity * edgeFade(in.position.y, frame.viewSize.y);
        if (color.a <= 0.0) { discard_fragment(); }
        return color;
    }

    fragment float4 shipLineFragment(LineOut in [[stage_in]],
                                     constant FrameUniforms &frame [[buffer(0)]],
                                     constant LineUniforms &line [[buffer(1)]],
                                     texture2d<float> coverage [[texture(0)]]) {
        float4 color = shadeLine(line, coverage, in.uv * line.textureSize) * edgeFade(in.position.y, frame.viewSize.y);
        if (color.a <= 0.0) { discard_fragment(); }
        return color;
    }

    // MARK: Scrim

    struct ScrimOut {
        float4 position [[position]];
        float2 viewPoint;
    };

    vertex ScrimOut lyricsScrimVertex(uint vid [[vertex_id]], constant FrameUniforms &frame [[buffer(0)]]) {
        float2 corner = float2(vid & 1, (vid >> 1) & 1);
        ScrimOut out;
        out.position = float4(corner.x * 2.0 - 1.0, 1.0 - corner.y * 2.0, 0.0, 1.0);
        out.viewPoint = corner * frame.viewSize;
        return out;
    }

    /// Visual stildeki `Scrim` ile aynı duraklar: merkez opaklık, %55'te %60'ı, kenarda 0.
    fragment float4 lyricsScrimFragment(ScrimOut in [[stage_in]], constant FrameUniforms &frame [[buffer(0)]]) {
        float2 d = (in.viewPoint - frame.viewSize * 0.5) / (frame.viewSize * 0.5);
        float r = length(d);
        float k = r < 0.55 ? mix(1.0, 0.6, r / 0.55) : mix(0.6, 0.0, saturate((r - 0.55) / 0.45));
        float alpha = frame.scrimOpacity * k;
        return float4(0.0, 0.0, 0.0, alpha);
    }
    """
}

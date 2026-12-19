// SPDX-License-Identifier: GPL-3.0-or-later

/// Metal ile çizilen söz stillerinin shader'ları: Fisheye (M5-T10), Ship (M5-T11), simgeler (M5-T12) ve kelime
/// dörtgenleri (M7S: Odak). Çalışma zamanında bir kez derlenir
/// (docs/trd.md §1 shader yerleşimi: saf Metal shader'lar `Rendering` paketinde Swift metni; `swift test` Metal
/// Toolchain istemez).
///
/// - Satır başına bir dörtgen; satır dokusu (alfa kaplama) bir kez üretilir, renk ve dolgu burada uygulanır.
/// - Fisheye (`fisheyeLine*`): dörtgen satırın lensten sonra kaplayabileceği bölgeyi örter; parça shader'ı çıktı
///   noktasını lensle kaynağa çevirip dokuyu orada örnekler. Tam ekran ara doku yoktur.
/// - Ship (`shipLine*`): satırlar eğik bir duvar düzleminde; köşe shader'ı duvarı X ekseninde eğip Y ekseninde
///   sallar ve perspektifle yansıtır. Aktif kelime 1,06 ölçekte, altında dokunun bulanık mip düzeyinden parıltı.
/// - Kelime (`word*`): satır dokusundan tek kelimenin kutusu; konum, ölçek, dönme, eğiklik, mip bulanıklığı ve
///   yönlü/radyal hareket bulanıklığıyla (Odak stili).
/// - Kâğıt (`paper*`): Kolaj'ın eğik, yamuk ve tırtıklı şeridi ve gölgesi.
/// - Şekil (`shape*`): Takımyıldız'ın bağlantı çizgileri ve nişangâhı.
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
        float coverageGamma; // kaplama eğrisi (1: olduğu gibi; < 1 yazıyı dolgunlaştırır, Visual SwiftUI ile eşleşsin)
        float pad0;
        float pad1;
        float pad2;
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
        float a = pow(coverage.sample(coverageSampler, sampleT / size).r, line.coverageGamma);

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

    // MARK: Kelime (Odak ve sonraki kelime stilleri)

    struct WordUniforms {
        float2 center;       // görünümde piksel
        float2 size;         // görünümde piksel (çizilen kelime kutusu)
        float4 uvRect;       // satır dokusunda kelime kutusu (piksel): x0, y0, x1, y1
        float2 textureSize;  // doku pikseli
        float rotation;      // radyan (saat yönü)
        float skew;          // yatay eğiklik (x += skew · y, kutu yüksekliği oranında)
        float opacity;
        float lod;           // ek mip düzeyi (alan derinliği bulanıklığı)
        float2 blur;         // yönlü hareket bulanıklığı (görünüm pikseli)
        float zoomBlur;      // radyal (vuruş) bulanıklığı, kutu oranı
        float glow;          // 0…1, vurgu renginde dış parıltı
        float margin;        // dörtgenin kutudan taşma payı (piksel): bulanıklık ve parıltı için
        float pad0;
        float4 color;
        float4 glowColor;
    };

    struct WordOut {
        float4 position [[position]];
        float2 local;        // kelime kutusunda 0…1 (payda dışarı taşar)
    };

    vertex WordOut wordVertex(uint vid [[vertex_id]],
                              constant FrameUniforms &frame [[buffer(0)]],
                              constant WordUniforms &word [[buffer(1)]]) {
        float2 corner = float2(vid & 1, (vid >> 1) & 1);
        float2 grow = float2(word.margin) / max(word.size, float2(1.0));
        float2 local = -grow + corner * (1.0 + grow * 2.0);
        float2 p = (local - 0.5) * word.size;
        p.x += word.skew * p.y;
        float c = cos(word.rotation), s = sin(word.rotation);
        p = float2(p.x * c - p.y * s, p.x * s + p.y * c) + word.center;
        WordOut out;
        out.position = float4(p.x / frame.viewSize.x * 2.0 - 1.0, 1.0 - p.y / frame.viewSize.y * 2.0, 0.0, 1.0);
        out.local = local;
        return out;
    }

    /// Kelime kutusundaki kaplama (`lod`: mip düzeyi): kutunun dışı 0. Örnek her zaman alınır, sonra maskelenir;
    /// dallanmada örtük türev tanımsız kalıp kutu kenarında yanlış (çok bulanık) mip düzeyi seçiliyordu.
    static float wordCoverage(constant WordUniforms &word, texture2d<float> coverage, float2 local, float lod) {
        float2 t = mix(word.uvRect.xy, word.uvRect.zw, clamp(local, 0.0, 1.0)) / word.textureSize;
        float c = coverage.sample(coverageSampler, t, level(lod)).r;
        return (any(local < 0.0) || any(local > 1.0)) ? 0.0 : c;
    }

    fragment float4 wordFragment(WordOut in [[stage_in]],
                                 constant FrameUniforms &frame [[buffer(0)]],
                                 constant WordUniforms &word [[buffer(1)]],
                                 texture2d<float> coverage [[texture(0)]]) {
        // Mip düzeyi: ekrandaki küçülme (doku pikseli / ekran pikseli) + alan derinliği bulanıklığı.
        float2 texel = (word.uvRect.zw - word.uvRect.xy);
        float2 dx = dfdx(in.local) * texel, dy = dfdy(in.local) * texel;
        float lod = max(0.5 * log2(max(max(dot(dx, dx), dot(dy, dy)), 1e-8)), 0.0) + word.lod;
        float a = 0.0;
        float2 blurUV = word.blur / max(word.size, float2(1.0));
        if (length(word.blur) > 0.5 || word.zoomBlur > 0.002) {
            // 7 örnek: yönlü kayma ve kutu ortasına doğru radyal yakınlaşma birlikte.
            for (int k = 0; k < 7; k++) {
                float f = float(k) / 6.0 - 0.5;
                float2 l = in.local + blurUV * f;
                l = 0.5 + (l - 0.5) * (1.0 + word.zoomBlur * f);
                a += wordCoverage(word, coverage, l, lod);
            }
            a /= 7.0;
        } else {
            a = wordCoverage(word, coverage, in.local, lod);
        }
        float alpha = a * word.color.a * word.opacity;
        float4 result = float4(word.color.rgb * alpha, alpha);
        if (word.glow > 0.0) {
            float2 l = clamp(in.local, 0.0, 1.0);
            float2 t = mix(word.uvRect.xy, word.uvRect.zw, l) / word.textureSize;
            float inside = all(in.local == l) ? 1.0 : 0.6;
            float g = coverage.sample(coverageSampler, t, level(4.0)).r * word.glow * word.opacity * inside;
            float glowAlpha = g * (1.0 - alpha);
            result += float4(word.glowColor.rgb * glowAlpha, glowAlpha);
        }
        result *= edgeFade(in.position.y, frame.viewSize.y);
        if (result.a <= 0.0) { discard_fragment(); }
        return result;
    }

    // MARK: Kâğıt şerit (Kolaj)

    struct PaperUniforms {
        float2 center;       // görünümde piksel
        float2 size;         // şerit kutusu (piksel)
        float rotation;      // radyan
        float skew;          // yatay eğiklik
        float opacity;
        float seed;          // kenar eğimleri ve tırtıklar bundan türetilir
        float4 color;
    };

    struct PaperOut {
        float4 position [[position]];
        float2 p;            // şerit merkezine göre piksel (dönmeden önce)
    };

    static float paperHash(float x, float seed) {
        return fract(sin(x * 12.9898 + seed * 78.233) * 43758.5453);
    }

    vertex PaperOut paperVertex(uint vid [[vertex_id]],
                                constant FrameUniforms &frame [[buffer(0)]],
                                constant PaperUniforms &paper [[buffer(1)]]) {
        float2 corner = float2(vid & 1, (vid >> 1) & 1);
        // Kenar eğimleri kutudan biraz taşabilir: pay.
        float2 half_ = paper.size * 0.5 + paper.size.y * 0.12 + 2.0;
        float2 p = (corner * 2.0 - 1.0) * half_;
        float2 q = p;
        q.x += paper.skew * q.y;
        float c = cos(paper.rotation), s = sin(paper.rotation);
        q = float2(q.x * c - q.y * s, q.x * s + q.y * c) + paper.center;
        PaperOut out;
        out.position = float4(q.x / frame.viewSize.x * 2.0 - 1.0, 1.0 - q.y / frame.viewSize.y * 2.0, 0.0, 1.0);
        out.p = p;
        return out;
    }

    /// Kesilmiş kâğıt: dört kenar hafif eğik (yamuk), kenarlar 3 piksellik adımlarla tırtıklı, yüzeyde hafif doku.
    fragment float4 paperFragment(PaperOut in [[stage_in]],
                                  constant FrameUniforms &frame [[buffer(0)]],
                                  constant PaperUniforms &paper [[buffer(1)]]) {
        float2 h = paper.size * 0.5;
        float2 p = in.p;
        float hy = paper.size.y;
        float2 n = p / max(h, float2(1.0));
        float r1 = paperHash(1.0, paper.seed) * 2.0 - 1.0, r2 = paperHash(2.0, paper.seed) * 2.0 - 1.0;
        float r3 = paperHash(3.0, paper.seed) * 2.0 - 1.0, r4 = paperHash(4.0, paper.seed) * 2.0 - 1.0;
        float r5 = paperHash(5.0, paper.seed) * 2.0 - 1.0, r6 = paperHash(6.0, paper.seed) * 2.0 - 1.0;
        float left = -h.x + r1 * 0.05 * hy + n.y * r2 * 0.09 * hy;
        float right = h.x + r3 * 0.05 * hy + n.y * r4 * 0.09 * hy;
        float top = -h.y + n.x * r5 * 0.04 * hy;
        float bottom = h.y + n.x * r6 * 0.04 * hy;
        float jagV = (paperHash(floor(p.y / 3.0), paper.seed) - 0.5) * 1.4;
        float jagH = (paperHash(floor(p.x / 3.0) + 50.0, paper.seed) - 0.5) * 1.0;
        float d = min(min(p.x - left - jagV, right - p.x + jagV), min(p.y - top - jagH, bottom - p.y + jagH));
        float a = clamp(d + 0.5, 0.0, 1.0) * paper.opacity * paper.color.a;
        float grain = 0.95 + 0.05 * paperHash(floor(p.x / 2.0) * 31.0 + floor(p.y / 2.0), paper.seed);
        float4 result = float4(paper.color.rgb * grain * a, a) * edgeFade(in.position.y, frame.viewSize.y);
        if (result.a <= 0.0) { discard_fragment(); }
        return result;
    }

    // MARK: Şekiller (Takımyıldız: çizgi, nokta, nişangâh)

    struct ShapeUniforms {
        float2 a;            // çizgi başı / nokta ve nişangâh merkezi (piksel)
        float2 b;            // çizgi sonu
        float thickness;     // çizgi kalınlığı (piksel)
        float radius;        // nokta ya da nişangâh yarıçapı (piksel)
        float opacity;
        float mode;          // 0: çizgi, 1: işaretçi (çember + yıldız), 2: küçük yıldız (düğüm)
        float4 color;
        float4 accent;       // nişangâh merkezindeki parıltı
    };

    struct ShapeOut {
        float4 position [[position]];
        float2 p;
    };

    vertex ShapeOut shapeVertex(uint vid [[vertex_id]],
                                constant FrameUniforms &frame [[buffer(0)]],
                                constant ShapeUniforms &shape [[buffer(1)]]) {
        float2 corner = float2(vid & 1, (vid >> 1) & 1);
        float extent = max(shape.thickness, shape.radius * 1.5) + 2.0;   // hale 1,35 R'de biter
        float2 low = min(shape.a, shape.b) - extent, high = max(shape.a, shape.b) + extent;
        float2 p = mix(low, high, corner);
        ShapeOut out;
        out.position = float4(p.x / frame.viewSize.x * 2.0 - 1.0, 1.0 - p.y / frame.viewSize.y * 2.0, 0.0, 1.0);
        out.p = p;
        return out;
    }

    static float segmentDistance(float2 p, float2 a, float2 b) {
        float2 ab = b - a;
        float t = clamp(dot(p - a, ab) / max(dot(ab, ab), 1e-4), 0.0, 1.0);
        return length(p - (a + ab * t));
    }

    /// Çizgi: kenarı yumuşatılmış kapsül. İşaretçi: ince çember, içinde uzun ışınlı dört köşeli yıldız ve parlak
    /// çekirdek; çevresinde vurgu renginde hafif hale. Küçük yıldız: düğümler için çembersiz kısa ışınlı yıldız.
    fragment float4 shapeFragment(ShapeOut in [[stage_in]],
                                  constant FrameUniforms &frame [[buffer(0)]],
                                  constant ShapeUniforms &shape [[buffer(1)]]) {
        float4 result = float4(0.0);
        if (shape.mode < 0.5) {
            float d = segmentDistance(in.p, shape.a, shape.b);
            float a = clamp(shape.thickness * 0.5 - d + 0.5, 0.0, 1.0) * shape.color.a * shape.opacity;
            result = float4(shape.color.rgb * a, a);
        } else {
            // İşaretçi: ince çember + uzun, sivrilen ışınlı dört köşeli yıldız + parlak çekirdek; çevresinde vurgu
            // renginde hafif hale. Küçük yıldız (düğüm): çembersiz, kısa ışınlı aynı yıldız.
            bool marker = shape.mode < 1.5;
            float2 q = in.p - shape.a;
            float r = length(q);
            float R = shape.radius;
            float w = shape.thickness * 0.5;
            float ring = marker ? clamp(w - abs(r - R) + 0.5, 0.0, 1.0) * 0.8 : 0.0;
            float2 aq = abs(q);
            float L = marker ? R * 0.95 : R;
            float w0 = marker ? max(R * 0.08, 0.9) : max(R * 0.16, 0.75);
            float rayX = aq.x < L ? clamp(w0 * pow(1.0 - aq.x / L, 1.7) - aq.y + 0.5, 0.0, 1.0) : 0.0;
            float rayY = aq.y < L ? clamp(w0 * pow(1.0 - aq.y / L, 1.7) - aq.x + 0.5, 0.0, 1.0) : 0.0;
            float core = exp(-r / max(R * (marker ? 0.1 : 0.2), 0.6));
            float white = max(max(ring, max(rayX, rayY)), core) * shape.color.a;
            // Hale dörtgenin kenarına varmadan sıfıra iner (yoksa kenar soluk bir kare olarak görünüyordu).
            float halo = exp(-r / (R * 0.4)) * (1.0 - smoothstep(R * 0.9, R * 1.35, r)) * shape.accent.a * (1.0 - white);
            float a = white + halo;
            float3 rgb = (shape.color.rgb * white + shape.accent.rgb * halo) / max(a, 1e-4);
            a *= shape.opacity;
            result = float4(rgb * a, a);
        }
        result *= edgeFade(in.position.y, frame.viewSize.y);
        if (result.a <= 0.0) { discard_fragment(); }
        return result;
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

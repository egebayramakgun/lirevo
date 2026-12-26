// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import Metal
import Testing
@testable import Rendering
import SceneEngine

@Suite struct RimGeometryTests {
    @Test func uniformsMatchShaderLayout() {
        #expect(MemoryLayout<RimUniforms>.stride == 96)
        #expect(MemoryLayout<RimUniforms>.offset(of: \.colorA) == 64)
        #expect(MemoryLayout<RimUniforms>.offset(of: \.colorB) == 80)
    }

    @Test func stripsCoverEdgesWithoutOverlapAndLeaveCenterFree() {
        let size = CGSize(width: 1728, height: 1117)
        let geometry = RimGeometry(screenSize: size, cornerRadius: 10, params: RimParams())
        #expect(geometry.strips.map(\.edge) == [.top, .bottom, .left, .right])
        let b = CGFloat(geometry.band)
        #expect(geometry.band == RimParams().peakReach.rounded(.up))
        for (i, a) in geometry.strips.enumerated() {
            for other in geometry.strips[(i + 1)...] { #expect(a.rect.intersection(other.rect).isEmpty) }
        }
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        #expect(geometry.strips.allSatisfy { !$0.rect.contains(center) })
        // Kenara b'den yakın her nokta bir şeritte.
        for p in [CGPoint(x: 1, y: 500), CGPoint(x: 900, y: 1), CGPoint(x: 1727, y: 600), CGPoint(x: 800, y: 1116), CGPoint(x: b - 1, y: b - 1)] {
            #expect(geometry.strips.contains { $0.rect.contains(p) }, "\(p) kapsanmıyor")
        }
        #expect(geometry.coverage < 0.6)
    }

    @Test func bandIsCappedOnSmallScreens() {
        let geometry = RimGeometry(screenSize: CGSize(width: 400, height: 300), cornerRadius: 0, params: RimParams(glow: 100))
        #expect(geometry.band == 75)
    }

    @Test func reachIsWhereLightFallsToOnePercent() {
        let p = RimParams(thickness: 10, glow: 20)
        #expect(abs(exp(-(p.reach - p.thickness) / p.falloff) - 0.01) < 1e-9)
    }
}

/// GPU kullanan test grupları (ışık çizimi, söz snapshot'ları) birbiriyle aynı anda çalışmaz: 5K GPU süresi ölçümü
/// başka bir GPU işiyle çakışınca şişiyor (M5-T9 bulgusu).
@Suite(.serialized) enum GPUSuites {}

extension GPUSuites {
@Suite(.serialized) struct RimLightRenderingTests {
    let size = CGSize(width: 400, height: 300)
    var params: RimParams { RimParams(thickness: 10, glow: 20, intensity: 0.8, primary: SIMD3(1, 0, 0), secondary: SIMD3(0, 0, 1)) }

    /// Ekran noktasının (pt, ölçek 1) RGBA baytları.
    private func pixel(_ point: CGPoint, in result: (textures: [MTLTexture], gpuSeconds: Double), geometry: RimGeometry) -> SIMD4<UInt8>? {
        guard let index = geometry.strips.firstIndex(where: { $0.rect.contains(point) }) else { return nil }
        let strip = geometry.strips[index], texture = result.textures[index]
        var bgra = [UInt8](repeating: 0, count: 4)
        let x = Int(point.x - strip.rect.minX), y = Int(point.y - strip.rect.minY)
        texture.getBytes(&bgra, bytesPerRow: 4, from: MTLRegionMake2D(x, y, 1, 1), mipmapLevel: 0)
        return SIMD4(bgra[2], bgra[1], bgra[0], bgra[3])
    }

    @Test func lightIsFullAtEdgeFadesInwardAndMaskedOutsideCorners() throws {
        let renderer = try RimLightRenderer()
        let geometry = RimGeometry(screenSize: size, cornerRadius: 20, params: params)
        let result = renderer.renderOffscreen(geometry: geometry, params: params, scale: 1, time: 0)
        #expect(result.textures.count == 4)
        let edge = try #require(pixel(CGPoint(x: 200, y: 2), in: result, geometry: geometry))
        #expect(abs(Int(edge.w) - 204) <= 2, "kenar alfa \(edge.w)")          // 0,8 yoğunluk
        let inner = try #require(pixel(CGPoint(x: 200, y: 60), in: result, geometry: geometry))
        // Düşüş × şerit sonuna doğru yumuşak sönüş (smoothstep(0,7·band, band)).
        func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double { let t = min(max((x - a) / (b - a), 0), 1); return t * t * (3 - 2 * t) }
        let band = geometry.band
        let expected = 0.8 * exp(-(60.5 - 10) / 16) * (1 - smoothstep(band * 0.7, band, 60.5)) * 255
        #expect(abs(Double(inner.w) - expected) <= 2, "iç alfa \(inner.w), beklenen \(expected)")
        let corner = try #require(pixel(CGPoint(x: 1, y: 1), in: result, geometry: geometry))
        #expect(corner.w == 0, "köşe dışı \(corner.w)")
        // Sol kenar da aynı yoğunlukta.
        let left = try #require(pixel(CGPoint(x: 2, y: 150), in: result, geometry: geometry))
        #expect(abs(Int(left.w) - 204) <= 2)
    }

    @Test func outputIsPremultipliedAndFadesToZeroAtStripEnd() throws {
        let renderer = try RimLightRenderer()
        let geometry = RimGeometry(screenSize: size, cornerRadius: 20, params: params)
        let result = renderer.renderOffscreen(geometry: geometry, params: params, scale: 1, time: 0)
        // Önceden çarpılmış alfa: hiçbir kanal alfayı aşmaz (ilk sürümde sRGB kodlama bunu bozuyordu).
        for (index, strip) in geometry.strips.enumerated() {
            let texture = result.textures[index]
            var bytes = [UInt8](repeating: 0, count: texture.width * texture.height * 4)
            texture.getBytes(&bytes, bytesPerRow: texture.width * 4, from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
            var worst = 0
            for i in stride(from: 0, to: bytes.count, by: 4) {
                worst = max(worst, Int(max(bytes[i], bytes[i + 1], bytes[i + 2])) - Int(bytes[i + 3]))
            }
            #expect(worst <= 1, "\(strip.edge): renk alfayı \(worst) aşıyor")
        }
        // Şeridin iç kenarında ışık tam sönmüş (şerit sınırı görünmez).
        let b = geometry.band
        let last = try #require(pixel(CGPoint(x: 200, y: b - 1), in: result, geometry: geometry))
        #expect(last.w <= 1, "şerit sonu alfa \(last.w)")
    }

    @Test func cornersCombineBothEdgesSmoothly() throws {
        let renderer = try RimLightRenderer()
        let geometry = RimGeometry(screenSize: size, cornerRadius: 20, params: params)
        let result = renderer.renderOffscreen(geometry: geometry, params: params, scale: 1, time: 0)
        // Köşeye yakın nokta iki kenardan da ışık alır: yalnız bir kenara aynı uzaklıktaki noktadan parlak.
        let corner = try #require(pixel(CGPoint(x: 30, y: 30), in: result, geometry: geometry))
        let edgeOnly = try #require(pixel(CGPoint(x: 200, y: 30), in: result, geometry: geometry))
        #expect(corner.w > edgeOnly.w)
        // Köşegen boyunca komşu pikseller arasında sıçrama yok (çapraz "çerçeve" çizgisi).
        for d in stride(from: 15.0, to: 60, by: 5) {
            let onDiagonal = try #require(pixel(CGPoint(x: d, y: d), in: result, geometry: geometry))
            let beside = try #require(pixel(CGPoint(x: d + 1, y: d), in: result, geometry: geometry))
            #expect(abs(Int(onDiagonal.w) - Int(beside.w)) <= 6, "d=\(d): \(onDiagonal.w) / \(beside.w)")
        }
    }

    @Test func stripsJoinSeamlessly() throws {
        let renderer = try RimLightRenderer()
        let geometry = RimGeometry(screenSize: size, cornerRadius: 20, params: params)
        let result = renderer.renderOffscreen(geometry: geometry, params: params, scale: 1, time: 0)
        let b = CGFloat(geometry.band)
        // Üst şeridin son satırı ile sol şeridin ilk satırı komşu pikseller.
        for x in [3.0, 8.0, 30.0] {
            let above = try #require(pixel(CGPoint(x: x, y: b - 1), in: result, geometry: geometry))
            let below = try #require(pixel(CGPoint(x: x, y: b), in: result, geometry: geometry))
            for c in 0..<4 { #expect(abs(Int(above[c]) - Int(below[c])) <= 3, "x=\(x) kanal \(c): \(above) / \(below)") }
        }
    }

    @Test func gradientFlowsOverTime() throws {
        let renderer = try RimLightRenderer()
        let geometry = RimGeometry(screenSize: size, cornerRadius: 20, params: params)
        let a = renderer.renderOffscreen(geometry: geometry, params: params, scale: 1, time: 0)
        let b = renderer.renderOffscreen(geometry: geometry, params: params, scale: 1, time: 3)   // çeyrek tur
        let point = CGPoint(x: 200, y: 2)
        let p0 = try #require(pixel(point, in: a, geometry: geometry)), p1 = try #require(pixel(point, in: b, geometry: geometry))
        #expect(p0.w == p1.w)                       // yoğunluk aynı
        #expect(p0.x != p1.x || p0.z != p1.z)       // renk değişti
        // Tekrarlanabilir.
        let again = renderer.renderOffscreen(geometry: geometry, params: params, scale: 1, time: 0)
        #expect(pixel(point, in: again, geometry: geometry) == p0)
    }

    /// M4-T4: nabız yoğunluğu ve parıltıyı büyütür; en geniş parıltıda da ışık şerit sonunda sönmüş olur.
    @Test func pulseDynamicsBrightenAndWidenWithinStrip() throws {
        let renderer = try RimLightRenderer()
        let geometry = RimGeometry(screenSize: size, cornerRadius: 20, params: params)
        let base = renderer.renderOffscreen(geometry: geometry, params: params, scale: 1, time: 0)
        let peak = RimDynamics(intensityScale: 1.35, glowScale: RimDynamics.maxGlowScale, flowTime: 0, isContinuous: true)
        let pulsed = renderer.renderOffscreen(geometry: geometry, params: params, scale: 1, time: 0, dynamics: peak)
        let edge0 = try #require(pixel(CGPoint(x: 200, y: 2), in: base, geometry: geometry))
        let edge1 = try #require(pixel(CGPoint(x: 200, y: 2), in: pulsed, geometry: geometry))
        #expect(edge1.w > edge0.w)
        let in0 = try #require(pixel(CGPoint(x: 200, y: 40), in: base, geometry: geometry))
        let in1 = try #require(pixel(CGPoint(x: 200, y: 40), in: pulsed, geometry: geometry))
        #expect(Double(in1.w) > Double(in0.w) * 1.5, "parıltı genişlemeli: \(in0.w) → \(in1.w)")
        let last = try #require(pixel(CGPoint(x: 200, y: geometry.band - 1), in: pulsed, geometry: geometry))
        #expect(last.w <= 1)
        // Aşırı parıltı çarpanı `maxGlowScale`'e kırpılır.
        func inner(_ glow: Double) throws -> UInt8 {
            let d = RimDynamics(intensityScale: 1, glowScale: glow, flowTime: 0, isContinuous: true)
            let r = renderer.renderOffscreen(geometry: geometry, params: params, scale: 1, time: 0, dynamics: d)
            return try #require(pixel(CGPoint(x: 200, y: 40), in: r, geometry: geometry)).w
        }
        #expect(try inner(5) == inner(RimDynamics.maxGlowScale))
    }

    @Test func zeroIntensityDrawsNothing() throws {
        let renderer = try RimLightRenderer()
        var p = params
        p.intensity = 0
        let geometry = RimGeometry(screenSize: size, cornerRadius: 20, params: p)
        let result = renderer.renderOffscreen(geometry: geometry, params: p, scale: 1, time: 0)
        #expect(pixel(CGPoint(x: 200, y: 2), in: result, geometry: geometry)?.w == 0)
    }

    /// Kabul ölçütü (M4-T2): 5K ekranda GPU ≤ 1 ms. 2560×1440 pt @2x = 5120×2880 px, varsayılan parametreler.
    @Test(.realGPU) func fiveKFrameFitsGPUBudget() throws {
        let renderer = try RimLightRenderer()
        let geometry = RimGeometry(screenSize: CGSize(width: 2560, height: 1440), cornerRadius: 0, params: RimParams())
        // Üç tur, en iyi turun medyanı: paralel çalışan testlerin (snapshot çizimi) GPU yükü sonucu bozmasın.
        var medians: [Double] = []
        var times: [Double] = []
        for _ in 0..<3 {
            times = (0..<30).map { i in
                renderer.renderOffscreen(geometry: geometry, params: RimParams(), scale: 2, time: Double(i) / 60, storage: .private).gpuSeconds
            }.sorted()
            medians.append(times[times.count / 2])
        }
        let median = medians.min()!
        if ProcessInfo.processInfo.environment["LIREVO_PRINT_SCORES"] != nil {
            print(String(format: "SKOR 5K ışık: medyan %.3f ms, en düşük %.3f ms, kaplama %%%.0f", median * 1000, times[0] * 1000, geometry.coverage * 100))
        }
        #expect(median <= 0.001, "5K GPU medyan \(median * 1000) ms")
    }
}
}

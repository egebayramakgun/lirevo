// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Metal
import Testing
@testable import Rendering

@Suite struct NotchGeometryTests {
    @Test func notchFromRealMacBookProValues() {
        // 16" MacBook Pro (M1 Pro), macOS 27.2.1: safeAreaInsets.top 32, menü çubuğu alanları 0–771,5 ve 956,5–1728.
        let rect = NotchGeometry.rect(
            screenSize: CGSize(width: 1728, height: 1117), safeAreaTop: 32,
            leftArea: CGRect(x: 0, y: 1085, width: 771.5, height: 32),
            rightArea: CGRect(x: 956.5, y: 1085, width: 771.5, height: 32))
        #expect(rect == CGRect(x: 771.5, y: 0, width: 185, height: 32))
    }

    @Test func noNotchOnRegularScreens() {
        let size = CGSize(width: 2560, height: 1440)
        #expect(NotchGeometry.rect(screenSize: size, safeAreaTop: 0, leftArea: nil, rightArea: nil) == nil)
        #expect(NotchGeometry.rect(screenSize: size, safeAreaTop: 32, leftArea: nil, rightArea: nil) == nil)
        #expect(NotchGeometry.rect(screenSize: size, safeAreaTop: 32,
                                   leftArea: CGRect(x: 0, y: 0, width: 900, height: 32),
                                   rightArea: CGRect(x: 800, y: 0, width: 900, height: 32)) == nil)
    }

    @Test func wrapExtendsTopStripSkipDoesNot() {
        let notch = CGRect(x: 771.5, y: 0, width: 185, height: 32)
        let size = CGSize(width: 1728, height: 1117)
        let wrap = RimGeometry(screenSize: size, cornerRadius: 10, params: RimParams(notch: .wrap), notch: notch)
        #expect(wrap.topBand == (wrap.band + 32 + NotchGeometry.gap).rounded(.up))
        #expect(wrap.strips.first { $0.edge == .left }?.rect.minY == CGFloat(wrap.topBand))
        let skip = RimGeometry(screenSize: size, cornerRadius: 10, params: RimParams(notch: .skip), notch: notch)
        #expect(skip.topBand == skip.band)
        let none = RimGeometry(screenSize: size, cornerRadius: 10, params: RimParams())
        #expect(none.topBand == none.band && none.notch == nil)
    }

    @Test func uniformsIncludeNotch() {
        #expect(MemoryLayout<RimUniforms>.stride == 128)
        #expect(MemoryLayout<RimUniforms>.offset(of: \.notch) == 96)
    }
}

@Suite(.serialized) struct NotchRenderingTests {
    let size = CGSize(width: 600, height: 300)
    let notch = CGRect(x: 250, y: 0, width: 100, height: 24)

    private func params(_ mode: NotchMode) -> RimParams {
        RimParams(thickness: 10, glow: 20, intensity: 0.8, primary: SIMD3(1, 1, 1), secondary: SIMD3(1, 1, 1), notch: mode)
    }

    private func render(_ mode: NotchMode) throws -> (RimGeometry, [MTLTexture]) {
        let renderer = try RimLightRenderer()
        let geometry = RimGeometry(screenSize: size, cornerRadius: 0, params: params(mode), notch: notch)
        return (geometry, renderer.renderOffscreen(geometry: geometry, params: params(mode), scale: 1, time: 0).textures)
    }

    private func alpha(_ point: CGPoint, _ geometry: RimGeometry, _ textures: [MTLTexture]) -> Int? {
        guard let i = geometry.strips.firstIndex(where: { $0.rect.contains(point) }) else { return nil }
        let strip = geometry.strips[i]
        var bgra = [UInt8](repeating: 0, count: 4)
        textures[i].getBytes(&bgra, bytesPerRow: 4, from: MTLRegionMake2D(Int(point.x - strip.rect.minX), Int(point.y - strip.rect.minY), 1, 1), mipmapLevel: 0)
        return Int(bgra[3])
    }

    @Test func wrapDarkensNotchAndLightsItsEdge() throws {
        let (geometry, textures) = try render(.wrap)
        #expect(alpha(CGPoint(x: 300, y: 10), geometry, textures) == 0, "notch içi")
        #expect(alpha(CGPoint(x: 300, y: 26), geometry, textures) == 0, "notch + boşluk içi")
        let below = try #require(alpha(CGPoint(x: 300, y: 29), geometry, textures))
        #expect(below >= 200, "notch'un hemen altı parlak olmalı: \(below)")
        let side = try #require(alpha(CGPoint(x: 245, y: 10), geometry, textures))
        #expect(side >= 200, "notch'un yanı parlak olmalı: \(side)")
        #expect(abs((alpha(CGPoint(x: 100, y: 2), geometry, textures) ?? 0) - 204) <= 2)   // notch'tan uzak kenar
    }

    @Test func skipCutsTopLightUnderNotch() throws {
        let (geometry, textures) = try render(.skip)
        #expect((alpha(CGPoint(x: 300, y: 2), geometry, textures) ?? 255) <= 1, "notch aralığında üst ışık kesilmeli")
        #expect((alpha(CGPoint(x: 300, y: 29), geometry, textures) ?? 255) <= 1)
        #expect(abs((alpha(CGPoint(x: 100, y: 2), geometry, textures) ?? 0) - 204) <= 2)
        // Kesik yumuşak kenarlı: notch kenarının hemen dışında ışık kısmen var.
        let edge = try #require(alpha(CGPoint(x: 244, y: 2), geometry, textures))
        #expect(edge > 0 && edge < 204)
    }

    @Test func notchModesKeepStripsSeamless() throws {
        for mode in [NotchMode.wrap, .skip] {
            let (geometry, textures) = try render(mode)
            let t = CGFloat(geometry.topBand)
            for x in [3.0, 20.0] {
                let a = try #require(alpha(CGPoint(x: x, y: t - 1), geometry, textures))
                let b = try #require(alpha(CGPoint(x: x, y: t), geometry, textures))
                #expect(abs(a - b) <= 3, "\(mode) x=\(x): \(a) / \(b)")
            }
        }
    }
}

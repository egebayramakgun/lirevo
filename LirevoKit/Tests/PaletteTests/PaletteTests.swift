// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import os
import Persistence
import Testing
@testable import Palette

@Suite struct OKLabTests {
    @Test func knownValues() {
        let white = OKLab(sRGB: SIMD3(1, 1, 1))
        #expect(abs(white.L - 1) < 1e-3 && abs(white.a) < 1e-3 && abs(white.b) < 1e-3)
        let black = OKLab(sRGB: SIMD3(0, 0, 0))
        #expect(abs(black.L) < 1e-6)
        // Ottosson'un referans değeri: saf kırmızı ≈ (0.6279, 0.2249, 0.1258)
        let red = OKLab(sRGB: SIMD3(1, 0, 0))
        #expect(abs(red.L - 0.6279) < 1e-3 && abs(red.a - 0.2249) < 1e-3 && abs(red.b - 0.1258) < 1e-3)
        #expect(abs(contrastRatio(white, black) - 21) < 0.01)
    }

    @Test func roundTripsThroughSRGBAndHex() {
        for hex in ["#FF6B9A", "#6B8BFF", "#8E8E93", "#F5F5F7", "#123456", "#000000", "#FFFFFF"] {
            #expect(OKLab(hex: hex)?.hex == hex)
        }
        let color = OKLab(hex: "#FF6B9A")!
        #expect(OKLab(storageString: color.storageString)!.distance(to: color) < 1e-5)
        #expect(OKLab(hex: "nope") == nil && OKLab(storageString: "1,2") == nil)
    }

    @Test func clampingKeepsHueAndLightness() {
        let wild = OKLab(L: 0.7, chroma: 0.5, hue: 2.0)
        #expect(!wild.isInSRGBGamut)
        let clamped = wild.clampedToSRGB()
        #expect(clamped.isInSRGBGamut)
        #expect(abs(clamped.L - 0.7) < 1e-9 && abs(clamped.hue - 2.0) < 1e-6 && clamped.chroma < 0.5)
    }

    @Test func deltaE76MatchesCIELABScale() {
        let white = OKLab(sRGB: SIMD3(1, 1, 1)), black = OKLab(sRGB: SIMD3(0, 0, 0))
        #expect(abs(white.deltaE76(to: black) - 100) < 0.1)
    }
}

@Suite struct PaletteExtractorTests {
    static let covers = SyntheticCovers.all

    @Test func thereAreTwentyCovers() {
        #expect(Self.covers.count == 20)
    }

    @Test(arguments: SyntheticCovers.all)
    func isDeterministicAndReadable(cover: SyntheticCovers.Cover) throws {
        let first = try PaletteExtractor.extract(imageData: cover.data)
        let second = try PaletteExtractor.extract(imageData: cover.data)
        #expect(first == second, "deterministik değil")

        let resolved = PaletteMapper.resolve(first)
        #expect(ContrastGuard.contrast(of: resolved.lyric) >= 4.5, "lyric kontrastı")
        #expect(ContrastGuard.contrast(of: resolved.highlight) >= 4.5, "highlight kontrastı")
        #expect(ContrastGuard.contrast(of: resolved.secondary) >= 3.0, "secondary kontrastı")
        for color in [resolved.lyric, resolved.highlight, resolved.secondary, resolved.rimPrimary, resolved.rimSecondary] {
            #expect(color.isInSRGBGamut, "gamut dışı")
            #expect(color.L.isFinite && color.a.isFinite && color.b.isFinite)
        }
        // Işık rolleri koyu olamaz (ekran kenarı ışığı).
        #expect(resolved.rimPrimary.L >= PaletteMapper.minimumRimLightness - 1e-9)
        #expect(resolved.rimSecondary.L >= PaletteMapper.minimumRimLightness - 1e-9)
        // lyric neredeyse beyaz: L ≥ 0,95'e yakın, kroma ≤ 0,03.
        #expect(resolved.lyric.chroma <= 0.03 + 1e-9 && resolved.lyric.L >= 0.94)
        if let expected = cover.expectMonochrome {
            #expect(first.isMonochrome == expected, "monokrom tespiti")
        }
    }

    @Test func dominantColorBecomesPrimary() throws {
        let red = try PaletteExtractor.extract(imageData: Self.covers[0].data)
        #expect(red.primary.deltaE76(to: OKLab(sRGB: SIMD3(0.85, 0.1, 0.12))) < 5)
        let khaki = try PaletteExtractor.extract(imageData: Self.covers[17].data)
        #expect(khaki.primary.deltaE76(to: OKLab(sRGB: SIMD3(0.42, 0.42, 0.25))) < 5)
    }

    @Test func distinctSecondColorBecomesHighlight() throws {
        for index in [5, 6, 7, 11, 15, 18] {
            let p = try PaletteExtractor.extract(imageData: Self.covers[index].data)
            #expect(p.highlight.deltaE76(to: p.primary) >= 25, "\(Self.covers[index].name)")
        }
        // Küçük (%5) ama canlı sarı kare vurgu olur.
        let green = try PaletteExtractor.extract(imageData: Self.covers[7].data)
        #expect(green.highlight.deltaE76(to: OKLab(sRGB: SIMD3(1.0, 0.9, 0.1))) < 8)
    }

    @Test func darkPrimaryIsLiftedForRimButKeepsHue() throws {
        let navy = try PaletteExtractor.extract(imageData: Self.covers[1].data)
        #expect(navy.primary.L < 0.4)
        let resolved = PaletteMapper.resolve(navy)
        #expect(abs(resolved.rimPrimary.L - PaletteMapper.minimumRimLightness) < 1e-6)
        #expect(abs(resolved.rimPrimary.hue - navy.primary.hue) < 1e-6)
        // Zaten açık olan ışık rengi değişmez.
        let red = try PaletteExtractor.extract(imageData: Self.covers[0].data)
        let redRim = PaletteMapper.resolve(red).rimPrimary
        #expect(redRim.distance(to: red.primary.clampedToSRGB()) < 1e-6, "\(redRim) \(red.primary)")
    }

    @Test func monochromeCoverUsesNeutralAccent() throws {
        for index in [2, 3, 4] {
            let p = try PaletteExtractor.extract(imageData: Self.covers[index].data)
            #expect(p.isMonochrome)
            let resolved = PaletteMapper.resolve(p)
            #expect(resolved.highlight.distance(to: ContrastGuard.ensure(PaletteMapper.neutralAccent, minimum: 4.5)) < 1e-6)
            #expect(resolved.rimSecondary.distance(to: PaletteMapper.neutralAccent) < 1e-6)
        }
    }

    @Test func transparentPixelsAreIgnored() throws {
        let p = try PaletteExtractor.extract(imageData: Self.covers[19].data)
        #expect(p.primary.deltaE76(to: OKLab(sRGB: SIMD3(0.85, 0.1, 0.12))) < 5)
    }

    @Test func singleColorCoverStillGetsDistinctHighlight() throws {
        let p = try PaletteExtractor.extract(imageData: Self.covers[1].data)
        #expect(p.highlight.distance(to: p.primary) > 0.1)
        #expect(abs(p.highlight.hue - p.primary.hue) < 1e-6)
    }

    @Test func garbageDataThrows() {
        #expect(throws: PaletteError.undecodableImage) { try PaletteExtractor.extract(imageData: Data("not an image".utf8)) }
        #expect(throws: PaletteError.undecodableImage) { try PaletteExtractor.extract(imageData: Data()) }
    }

    @Test func saturationBoostAffectsOnlyAccentRoles() throws {
        let p = try PaletteExtractor.extract(imageData: Self.covers[5].data)
        let base = PaletteMapper.resolve(p), boosted = PaletteMapper.resolve(p, saturationBoost: -0.5)
        #expect(boosted.lyric == base.lyric && boosted.secondary == base.secondary)
        #expect(boosted.rimPrimary.chroma < base.rimPrimary.chroma)
    }

    @Test func extractionIsFastEnough() throws {
        let data = Self.covers[9].data
        let start = Date()
        for _ in 0..<10 { _ = try PaletteExtractor.extract(imageData: data) }
        // Release ölçümü ~4 ms/kapak (M1 Pro); optimizasyonsuz Debug derlemesi ~50 kat yavaş.
        #if DEBUG
        let limit = 0.5
        #else
        let limit = 0.05
        #endif
        #expect(Date().timeIntervalSince(start) / 10 < limit, "kapak başına \(limit) sn'den uzun")
    }
}

@Suite struct PaletteServiceTests {
    private final class Fetcher: Sendable {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let data: Data
        init(_ data: Data) { self.data = data }
        func fetch(_ url: URL) async throws -> Data {
            calls.withLock { $0 += 1 }
            return data
        }
    }

    private func next(_ stream: AsyncStream<PaletteReady>) async -> PaletteReady? {
        var iterator = stream.makeAsyncIterator()
        return await iterator.next()
    }

    @Test func publishesAndCachesByURL() async throws {
        let bus = EventBus()
        let events = bus.subscribe(to: PaletteReady.self)
        let fetcher = Fetcher(SyntheticCovers.all[5].data)
        let database = AppDatabase.inMemory()
        let service = PaletteService(database: database, eventBus: bus) { try await fetcher.fetch($0) }
        let url = URL(string: "https://i.scdn.co/image/abc")!

        await service.update(trackID: "t1", artwork: .url(url))
        let ready = await next(events)
        #expect(ready?.trackID == "t1" && ready?.extracted != nil)
        #expect(try await database.cachedPalette(artworkKey: url.absoluteString) != nil)

        // İkinci kez: önbellekten, indirme yok; aynı palet.
        await service.update(trackID: "t1", artwork: .url(url))
        #expect(fetcher.calls.withLock { $0 } == 1)
        #expect(await service.health == .ok)
    }

    /// M7-T3: elle renkler albüm paletinin yerine yayınlanır; kapatınca albüm paleti geri gelir.
    @Test func manualPaletteOverridesAlbum() async throws {
        let bus = EventBus()
        let events = bus.subscribe(to: PaletteReady.self)
        let service = PaletteService(database: nil, eventBus: bus) { _ in SyntheticCovers.all[5].data }
        await service.update(trackID: "t1", artwork: .url(URL(string: "https://i.scdn.co/image/m")!))
        let album = try #require(await next(events)?.palette)
        let manual = ResolvedPalette(lyric: OKLab(hex: "#FFFFFF")!, highlight: OKLab(hex: "#00FF00")!, secondary: OKLab(hex: "#808080")!,
                                     rimPrimary: OKLab(hex: "#00FF00")!, rimSecondary: OKLab(hex: "#0000FF")!)
        await service.setManual(manual)
        #expect(await next(events)?.palette == manual)
        await service.update(trackID: "t2", artwork: .url(URL(string: "https://i.scdn.co/image/m2")!))
        #expect(await next(events)?.palette == manual)                       // yeni parçada da elle
        await service.setManual(nil)
        #expect(await next(events)?.palette == album)
    }

    @Test func rawDataIsKeyedByHash() async throws {
        let bus = EventBus()
        let database = AppDatabase.inMemory()
        let service = PaletteService(database: database, eventBus: bus) { _ in throw URLError(.badURL) }
        let data = SyntheticCovers.all[0].data
        await service.update(trackID: "t", artwork: .data(data))
        let key = ArtworkInput.data(data).cacheKey
        #expect(key.hasPrefix("sha1:") && key.count == 45)
        #expect(try await database.cachedPalette(artworkKey: key)?.isMonochrome == false)
    }

    @Test func missingOrBrokenArtworkKeepsLastPalette() async {
        let bus = EventBus()
        let events = bus.subscribe(to: PaletteReady.self)
        let service = PaletteService(database: nil, eventBus: bus) { _ in Data("broken".utf8) }
        await service.update(trackID: "a", artwork: nil)
        await service.update(trackID: "b", artwork: .url(URL(string: "https://example.com/x.jpg")!))
        await service.update(trackID: "c", artwork: .url(URL(string: "http://example.com/x.jpg")!))
        #expect(await service.health == .degraded(reason: "artwork"))
        bus.finishAll()
        var count = 0
        for await _ in events { count += 1 }
        #expect(count == 0)
    }

    @Test func recoversHealthOnNextSuccess() async {
        let bus = EventBus()
        let service = PaletteService(database: nil, eventBus: bus) { _ in Data("broken".utf8) }
        await service.update(trackID: "b", artwork: .url(URL(string: "https://example.com/x.jpg")!))
        await service.update(trackID: "c", artwork: .data(SyntheticCovers.all[0].data))
        #expect(await service.health == .ok)
    }

    @Test func saturationChangeRepublishesLastPalette() async {
        let bus = EventBus()
        let events = bus.subscribe(to: PaletteReady.self)
        let service = PaletteService(database: nil, eventBus: bus) { _ in Data() }
        await service.update(trackID: "t", artwork: .data(SyntheticCovers.all[5].data))
        await service.setSaturationBoost(0.5)
        bus.finishAll()
        var received: [PaletteReady] = []
        for await event in events { received.append(event) }
        #expect(received.count == 2)
        #expect(received[1].palette.rimPrimary.chroma >= received[0].palette.rimPrimary.chroma - 1e-6, "\(received[0].palette.rimPrimary) \(received[1].palette.rimPrimary)")
    }
}

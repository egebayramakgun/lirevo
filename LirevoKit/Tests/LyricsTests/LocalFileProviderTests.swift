// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import Persistence
import Testing
@testable import Lyrics

/// Her test kendi geçici klasöründe.
final class TempFolder: Sendable {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.appending(path: "LirevoLyrics-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }

    @discardableResult
    func write(_ path: String, _ text: String, encoding: String.Encoding = .utf8) throws -> URL {
        let file = url.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.data(using: encoding)!.write(to: file)
        return file
    }
}

@Suite struct LocalFileProviderTests {
    let folder: TempFolder
    let provider: LocalFileProvider
    static let lrc = "[00:05.00]Copper morning\n[00:09.00]on the stairs\n"
    static let elrc = "[00:05.00]<00:05.00>Copper <00:05.60>morning<00:06.00>\n"

    init() throws {
        folder = try TempFolder()
        let root = folder.url
        provider = LocalFileProvider(folders: { [root] })
    }

    func query(_ title: String = "Copper Morning", _ artist: String = "Lirevo Test Ensemble", duration: TimeInterval = 182) -> TrackQuery {
        TrackQuery(title: title, artist: artist, duration: duration, source: "music")
    }

    @Test func matchesArtistDashTitle() async throws {
        try folder.write("Lirevo Test Ensemble - Copper Morning.lrc", Self.lrc)
        let result = try #require(try await provider.fetch(query()))
        #expect(result.provider == .local && result.providerRef == "Lirevo Test Ensemble - Copper Morning.lrc")
        #expect(result.parsed.lines.count == 2)
    }

    @Test func matchesTitleDashArtistTrackNumberAndDecoratedQuery() async throws {
        try folder.write("03. Copper Morning - Lirevo Test Ensemble.lrc", Self.lrc)
        #expect(try await provider.fetch(query("Copper Morning - Remastered 2011", "Lirevo Test Ensemble feat. Someone")) != nil)
    }

    @Test func titleOnlyFileUsesFolderOrTagForArtist() async throws {
        try folder.write("Lirevo Test Ensemble/Fixtures/Copper Morning.lrc", Self.lrc)
        #expect(try await provider.fetch(query()) != nil)
        // Başka sanatçının aynı adlı şarkısı: [ar:] etiketi çelişiyor → eşleşmez.
        let other = try TempFolder()
        try other.write("Copper Morning.lrc", "[ar:Somebody Else]\n" + Self.lrc)
        let p = LocalFileProvider(folders: { [other.url] })
        #expect(try await p.fetch(query()) == nil)
        // Sanatçı bilgisi hiç yoksa yalnız başlıkla kabul.
        let bare = try TempFolder()
        try bare.write("Copper Morning.lrc", Self.lrc)
        #expect(try await LocalFileProvider(folders: { [bare.url] }).fetch(query()) != nil)
    }

    @Test func wrongArtistOrTitleInNameDoesNotMatch() async throws {
        try folder.write("Somebody Else - Copper Morning.lrc", Self.lrc)
        try folder.write("Lirevo Test Ensemble - Copper Evening.lrc", Self.lrc)
        #expect(try await provider.fetch(query()) == nil)
    }

    @Test func lengthTagOutsideToleranceIsRejected() async throws {
        try folder.write("Lirevo Test Ensemble - Copper Morning.lrc", "[length:04:00]\n" + Self.lrc)
        #expect(try await provider.fetch(query(duration: 182)) == nil)
        #expect(try await provider.fetch(query(duration: 241)) != nil)
    }

    @Test func prefersWordTimingThenShallowerPath() async throws {
        try folder.write("Lirevo Test Ensemble - Copper Morning.lrc", Self.lrc)
        try folder.write("deep/Lirevo Test Ensemble - Copper Morning.lrc", Self.elrc)
        let result = try #require(try await provider.fetch(query()))
        #expect(result.parsed.hasWordTiming && result.providerRef == "deep/Lirevo Test Ensemble - Copper Morning.lrc")
        // Eşit puanda kısa yol.
        let other = try TempFolder()
        try other.write("a/b/Lirevo Test Ensemble - Copper Morning.lrc", Self.lrc)
        try other.write("a/Lirevo Test Ensemble - Copper Morning.lrc", Self.lrc)
        let p = LocalFileProvider(folders: { [other.url] })
        #expect(try await p.fetch(query())?.providerRef == "a/Lirevo Test Ensemble - Copper Morning.lrc")
    }

    @Test func readsTTMLAndLegacyEncodings() async throws {
        try folder.write("Lirevo Test Ensemble - Copper Morning.ttml",
                         #"<tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="5s" end="9s">Copper morning</p></div></body></tt>"#)
        #expect(try await provider.fetch(query())?.parsed.format == .ttml)
        let latin = try TempFolder()
        try latin.write("Lirevo Test Ensemble - Café Noir.lrc", "[00:01.00]Café au lait\n", encoding: .windowsCP1252)
        let result = try await LocalFileProvider(folders: { [latin.url] }).fetch(query("Café Noir"))
        #expect(result?.parsed.lines.first?.text == "Café au lait")
        let utf16 = try TempFolder()
        try utf16.write("Lirevo Test Ensemble - Copper Morning.lrc", "\u{FEFF}" + Self.lrc, encoding: .utf16LittleEndian)
        #expect(try await LocalFileProvider(folders: { [utf16.url] }).fetch(query())?.parsed.lines.count == 2)
    }

    @Test func skipsOtherExtensionsHiddenAndTooDeep() async throws {
        try folder.write("Lirevo Test Ensemble - Copper Morning.txt", Self.lrc)
        try folder.write(".hidden/Lirevo Test Ensemble - Copper Morning.lrc", Self.lrc)
        try folder.write("1/2/3/4/5/Lirevo Test Ensemble - Copper Morning.lrc", Self.lrc)
        #expect(try await provider.fetch(query()) == nil)
    }

    @Test func brokenFileIsSkipped() async throws {
        try folder.write("Lirevo Test Ensemble - Copper Morning.lrc", "no timestamps here at all")
        #expect(try await provider.fetch(query()) == nil)
    }

    @Test func missingFolderIsHarmless() async throws {
        let p = LocalFileProvider(folders: { [URL(filePath: "/nonexistent/\(UUID().uuidString)")] })
        #expect(try await p.fetch(query()) == nil)
    }

    @Test func nameMatching() {
        let root = URL(filePath: "/x")
        func m(_ name: String, _ title: String = "a b c", _ artist: String = "Band") -> LocalFileProvider.NameMatch? {
            LocalFileProvider.match(URL(filePath: "/x/\(name).lrc"), root: root, title: TrackIdentity.normalizedTitle(title),
                                    artist: TrackIdentity.normalizedArtist(artist))
        }
        #expect(m("Band - A B C") == .init(artistMatched: true))
        #expect(m("A B C - Band") == .init(artistMatched: true))
        #expect(m("12 A B C") == .init(artistMatched: false))
        #expect(m("01_A B C") == .init(artistMatched: false))
        #expect(m("Other - A B C") == nil)
        #expect(m("Band/A B C") == .init(artistMatched: true))
        #expect(m("Band - Part One - Part Two", "Part One - Part Two") == .init(artistMatched: true))
        #expect(m("A B C D") == nil)
    }
}

@Suite struct LocalFilesInChainTests {
    @Test func localFileWinsOverCacheAndIsNotCached() async throws {
        let folder = try TempFolder()
        let database = AppDatabase.inMemory()
        let http = MockHTTP()
        let query = TrackQuery(title: "Copper Morning", artist: "Lirevo Test Ensemble", duration: 182, source: "music")
        http.set("/" + query.trackID, .status(200, "[00:01.00]remote line\n"))
        let root = folder.url
        let chain = LyricsChain(
            providers: [LocalFileProvider(folders: { [root] }),
                        HTTPTextProvider(id: .lrclib, priority: 10, host: "lyrics.test", fetchHTTP: http.fetch)],
            cache: CacheProvider(database: database))

        // Önce uzak söz bulunup önbelleğe girer.
        #expect(try await chain.resolve(query).source == .provider(.lrclib))
        #expect(try await chain.resolve(query).source == .cache)
        // Kullanıcı dosya ekler: önbellek beklemeden yerel dosya kazanır ve önbellek değişmez.
        try folder.write("Lirevo Test Ensemble - Copper Morning.lrc", "[00:02.00]local line\n")
        let local = try await chain.resolve(query)
        #expect(local.source == .provider(.local) && !local.cached)
        #expect(local.outcome.result?.parsed.lines.first?.text == "local line")
        #expect(try await database.cachedLyrics(trackID: query.trackID)?.provider == "lrclib")
        #expect(http.calls.count == 1)
    }

    @Test func folderSettingsBookmarkRoundTrip() throws {
        let folder = try TempFolder()
        let suite = "LocalLyricsFolders.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(LocalLyricsFolders.customFolder(in: defaults) == nil)
        try LocalLyricsFolders.setCustomFolder(folder.url, in: defaults)
        #expect(LocalLyricsFolders.customFolder(in: defaults)?.standardizedFileURL.path == folder.url.standardizedFileURL.path)
        #expect(LocalLyricsFolders.existing(in: defaults).first?.standardizedFileURL.path == folder.url.standardizedFileURL.path)
        try LocalLyricsFolders.setCustomFolder(nil, in: defaults)
        #expect(LocalLyricsFolders.customFolder(in: defaults) == nil)
        #expect(LocalLyricsFolders.defaultFolder.path(percentEncoded: false).hasSuffix("/Music/Lyrics/"))
    }
}

// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation

/// Kullanıcının söz dosyaları (M5-T4, docs/trd.md §4.2, prd N-11): `~/Music/Lyrics` ve ayarlardan seçilen klasör.
///
/// - Dosyalar: `.lrc`, `.elrc`, `.ttml`, `.xml` (TTML). Alt klasörler en çok 4 düzey, en çok 5000 dosya taranır;
///   1 MB'tan büyük dosyalar atlanır.
/// - Eşleşme dosya adından: `Sanatçı - Başlık`, `Başlık - Sanatçı`, `Başlık`; baştaki parça numarası (`01 `, `01. `)
///   yok sayılır. Başlık normalize eşit olmalı. Sanatçı dosya adında, LRC `[ar:]` etiketinde ya da üst klasör adında
///   varsa o da eşit olmalı. `[length:]` varsa süre ±3 sn içinde olmalı.
/// - Birden çok aday: kelime zamanlı > satır zamanlı; sanatçısı doğrulanmış > doğrulanmamış; kısa yol.
/// - Önbellek kullanılmaz (`skipsCache`): eklenen ya da düzenlenen dosya hemen geçerli olur.
public struct LocalFileProvider: LyricsProvider {
    public let id = ProviderID.local
    public let priority = 0
    public var skipsCache: Bool { true }

    public static let extensions: Set<String> = ["lrc", "elrc", "ttml", "xml"]
    public static let maxDepth = 4
    public static let maxFiles = 5000
    public static let maxFileSize = 1_000_000
    public static let durationTolerance: TimeInterval = 3

    private let folders: @Sendable () -> [URL]

    /// `folders`: her aramada okunur (ayar değişikliği hemen geçerli).
    public init(folders: @escaping @Sendable () -> [URL]) {
        self.folders = folders
    }

    public func fetch(_ query: TrackQuery) async throws -> LyricsResult? {
        let wantTitle = TrackIdentity.normalizedTitle(query.title)
        let wantArtist = TrackIdentity.normalizedArtist(query.artist)
        guard !wantTitle.isEmpty else { return nil }

        var best: (score: Int, depth: Int, result: LyricsResult)?
        for root in folders() {
            for file in Self.candidateFiles(in: root) {
                try Task.checkCancellation()
                guard let name = Self.match(file.url, root: root, title: wantTitle, artist: wantArtist) else { continue }
                // Biçim uzantıdan: zamansız ".lrc" bozuk sayılır (düz metin olarak alınmaz).
                let format: LyricsFormat = ["ttml", "xml"].contains(file.url.pathExtension.lowercased()) ? .ttml : .lrc
                guard let raw = Self.read(file.url),
                      let parsed = try? LyricsParser.parse(raw, format: format) else { continue }
                // İçerikteki sanatçı / süre çelişiyorsa ele.
                if let ar = parsed.metadata["ar"].map(TrackIdentity.normalizedArtist), !ar.isEmpty, !wantArtist.isEmpty,
                   ar != wantArtist { continue }
                if query.duration > 0, let length = parsed.metadata["length"].flatMap(Self.parseLength),
                   abs(length - query.duration) > Self.durationTolerance { continue }
                let artistVerified = name.artistMatched || parsed.metadata["ar"] != nil
                let score = (parsed.hasWordTiming ? 4 : 0) + (parsed.isSynced ? 2 : 0) + (artistVerified ? 1 : 0)
                let result = LyricsResult(provider: id, providerRef: file.relativePath, raw: raw, parsed: parsed)
                if best == nil || score > best!.score || (score == best!.score && file.depth < best!.depth) {
                    best = (score, file.depth, result)
                }
            }
        }
        return best?.result
    }

    struct Candidate {
        let url: URL
        let relativePath: String
        let depth: Int
    }

    static func candidateFiles(in root: URL) -> [Candidate] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        let rootDepth = root.standardizedFileURL.pathComponents.count
        var out: [Candidate] = []
        for case let url as URL in enumerator {
            let depth = url.standardizedFileURL.pathComponents.count - rootDepth
            if depth > maxDepth { enumerator.skipDescendants(); continue }
            guard extensions.contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  (values.fileSize ?? 0) <= maxFileSize else { continue }
            let relative = url.standardizedFileURL.pathComponents.dropFirst(rootDepth).joined(separator: "/")
            out.append(Candidate(url: url, relativePath: relative, depth: depth))
            if out.count >= maxFiles { break }
        }
        return out
    }

    struct NameMatch: Equatable {
        /// Sanatçı dosya adında ya da üst klasör adında bulundu ve eşleşti.
        let artistMatched: Bool
    }

    /// Dosya adı (ve üst klasör) başlık/sanatçı ile uyuşuyor mu. Uyuşmazsa `nil`.
    static func match(_ url: URL, root: URL, title: String, artist: String) -> NameMatch? {
        var stem = url.deletingPathExtension().lastPathComponent
        if let range = stem.range(of: #"^\d{1,3}(\s*[.)_-]\s*|\s+)"#, options: .regularExpression) {
            stem.removeSubrange(range)
        }
        let parentNames = url.deletingLastPathComponent().standardizedFileURL.pathComponents
            .dropFirst(root.standardizedFileURL.pathComponents.count)
            .map(TrackIdentity.normalizedArtist)
        let parentHasArtist = !artist.isEmpty && parentNames.contains(artist)

        let parts = stem.components(separatedBy: " - ")
        if parts.count >= 2 {
            let first = parts[0], rest = parts.dropFirst().joined(separator: " - ")
            let last = parts.last!, head = parts.dropLast().joined(separator: " - ")
            // Sanatçı - Başlık
            if TrackIdentity.normalizedTitle(rest) == title {
                let a = TrackIdentity.normalizedArtist(first)
                if artist.isEmpty || a == artist { return NameMatch(artistMatched: !artist.isEmpty) }
            }
            // Başlık - Sanatçı
            if TrackIdentity.normalizedTitle(head) == title {
                let a = TrackIdentity.normalizedArtist(last)
                if artist.isEmpty || a == artist { return NameMatch(artistMatched: !artist.isEmpty) }
            }
        }
        // Yalnız başlık (başlığın kendisi " - " içerebilir).
        if TrackIdentity.normalizedTitle(stem) == title { return NameMatch(artistMatched: parentHasArtist) }
        return nil
    }

    static func read(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        if let text = String(data: data, encoding: .utf8) { return text }
        // Eski LRC dosyaları: UTF-16 (BOM'lu) ya da Windows-1252/Latin-1.
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return String(data: data, encoding: .utf16) }
        return String(data: data, encoding: .windowsCP1252)
    }

    /// `[length:]` değeri: `mm:ss`, `mm:ss.xx` ya da saniye.
    static func parseLength(_ value: String) -> TimeInterval? {
        let v = value.trimmingCharacters(in: .whitespaces)
        if let seconds = Double(v) { return seconds }
        return LRCParser.parseTime(Substring(v))
    }
}

/// Yerel söz klasörleri: varsayılan `~/Music/Lyrics` ve ayarlardan seçilen klasör (`lyrics.localFolder`, yer imi;
/// docs/backend_schema.md §3). Sandbox kapalı olduğu için güvenlik kapsamlı yer imi gerekmez; yer imi klasör
/// taşınsa ya da yeniden adlandırılsa da onu bulur.
public enum LocalLyricsFolders {
    public static let defaultsKey = "lyrics.localFolder"

    public static var defaultFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Music/Lyrics", directoryHint: .isDirectory)
    }

    /// Kullanıcının seçtiği klasörü yer imi olarak kaydeder (`nil` siler).
    public static func setCustomFolder(_ url: URL?, in defaults: UserDefaults) throws {
        guard let url else {
            defaults.removeObject(forKey: defaultsKey)
            return
        }
        defaults.set(try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil), forKey: defaultsKey)
    }

    /// Seçilen klasör; yer imi bayatlamışsa yenilenir, çözülemiyorsa `nil`.
    public static func customFolder(in defaults: UserDefaults) -> URL? {
        guard let data = defaults.data(forKey: defaultsKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
        else { return nil }
        if stale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            defaults.set(fresh, forKey: defaultsKey)
        }
        return url
    }

    /// Var olan klasörler: önce seçilen, sonra varsayılan (aynıysa bir kez).
    public static func existing(in defaults: UserDefaults) -> [URL] {
        var out: [URL] = []
        for url in [customFolder(in: defaults), defaultFolder].compactMap({ $0 }) {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory),
                  isDirectory.boolValue,
                  !out.contains(where: { $0.standardizedFileURL == url.standardizedFileURL }) else { continue }
            out.append(url)
        }
        return out
    }
}

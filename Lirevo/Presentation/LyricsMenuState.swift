// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Lyrics
import Observation
import UniformTypeIdentifiers

/// Menü panelindeki söz durumu satırı (M5-T15, docs/app_flow.md §3): söz bulunamadı → dosya ekle; yalnız senkronsuz
/// söz → "yine de göster" (yavaş kayan mod).
@MainActor
@Observable
final class LyricsMenuState {
    enum Status: Equatable {
        /// Söz var, aranıyor ya da parça yok: satır gösterilmez.
        case none
        case notFound
        /// Kaynaklara ulaşılamadı; bağlantı gelince yeniden denenir.
        case unreachable
        /// Yalnız senkronsuz söz var; `showing` yavaş kayan mod açık mı.
        case unsynced(showing: Bool)
        /// Dosya eklendi, yeniden aranıyor.
        case importing
    }

    var status: Status = .none
    /// Son içe aktarma hatası (kullanıcıya kısa metin).
    var importFailed = false

    @ObservationIgnored var onShowUnsynced: @MainActor (Bool) -> Void = { _ in }
    @ObservationIgnored var onAddFile: @MainActor () -> Void = {}
}

/// Kullanıcının seçtiği söz dosyasını yerel söz klasörüne parçanın adıyla kopyalar (`Sanatçı - Başlık.uzantı`,
/// `LocalFileProvider` bu adı eşler).
enum LyricsFileImporter {
    /// Dosya seçicide izin verilen uzantılar (`LocalFileProvider.extensions`).
    static var allowedTypes: [UTType] {
        LocalFileProvider.extensions.sorted().map { UTType(filenameExtension: $0) ?? .plainText }
    }

    /// Dosya adında kullanılamayan karakterler (`/`, `:`) ve baştaki nokta temizlenir.
    static func fileName(artist: String, title: String, extension ext: String) -> String {
        func clean(_ s: String) -> String {
            var out = s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            while out.hasPrefix(".") { out.removeFirst() }
            return out.isEmpty ? "Unknown" : out
        }
        return "\(clean(artist)) - \(clean(title)).\(ext.lowercased())"
    }

    /// Kopyalar; aynı adlı dosya varsa değiştirir. Hedef URL'yi döndürür.
    static func importFile(_ source: URL, artist: String, title: String, folder: URL = LocalLyricsFolders.defaultFolder) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appending(path: fileName(artist: artist, title: title, extension: source.pathExtension))
        guard source.standardizedFileURL != target.standardizedFileURL else { return target }
        if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
        try fm.copyItem(at: source, to: target)
        return target
    }
}

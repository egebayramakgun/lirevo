// SPDX-License-Identifier: GPL-3.0-or-later

import GRDB

/// Şema sürümleri (docs/backend_schema.md §2).
///
/// Kurallar:
/// - Her şema değişikliği **yeni** bir migration'dır; yayınlanmış bir migration asla değiştirilmez.
/// - Önbellek tablolarında uyumsuzlukta tabloyu düşürüp yeniden oluşturmak kabul edilir.
/// - `track_offset` (kullanıcının elle yaptığı senkron düzeltmeleri) **asla** düşürülmez.
/// - `eraseDatabaseOnSchemaChange` kullanılmaz: `track_offset`'i silerdi.
public enum Migrations {
    /// Bilinen tüm migration'ların adları, uygulanma sırasıyla.
    public static let identifiers = ["v1", "v2"]

    public static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1", migrate: v1)
        migrator.registerMigration("v2", migrate: v2)
        return migrator
    }

    /// v1: docs/backend_schema.md §2'deki şema, birebir.
    static func v1(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE track (
                id               TEXT PRIMARY KEY,
                source           TEXT NOT NULL,
                source_track_id  TEXT,
                title            TEXT NOT NULL,
                artist           TEXT NOT NULL,
                album            TEXT,
                duration_ms      INTEGER NOT NULL,
                norm_title       TEXT NOT NULL,
                norm_artist      TEXT NOT NULL,
                first_seen_at    INTEGER NOT NULL,
                last_played_at   INTEGER NOT NULL
            );
            CREATE INDEX idx_track_source ON track(source, source_track_id);

            CREATE TABLE lyrics_document (
                track_id         TEXT PRIMARY KEY REFERENCES track(id) ON DELETE CASCADE,
                status           TEXT NOT NULL,
                provider         TEXT,
                provider_ref     TEXT,
                language         TEXT,
                timing_quality   TEXT,
                is_instrumental  INTEGER NOT NULL DEFAULT 0,
                raw_format       TEXT,
                raw_payload      BLOB,
                fetched_at       INTEGER NOT NULL,
                expires_at       INTEGER NOT NULL
            );

            CREATE TABLE lyric_line (
                track_id         TEXT NOT NULL REFERENCES lyrics_document(track_id) ON DELETE CASCADE,
                idx              INTEGER NOT NULL,
                start_ms         INTEGER NOT NULL,
                end_ms           INTEGER NOT NULL,
                text             TEXT NOT NULL,
                translation      TEXT,
                translation_lang TEXT,
                romanized        TEXT,
                PRIMARY KEY (track_id, idx)
            );

            CREATE TABLE lyric_word (
                track_id         TEXT NOT NULL,
                line_idx         INTEGER NOT NULL,
                idx              INTEGER NOT NULL,
                start_ms         INTEGER NOT NULL,
                end_ms           INTEGER NOT NULL,
                text             TEXT NOT NULL,
                quality          TEXT NOT NULL,
                PRIMARY KEY (track_id, line_idx, idx),
                FOREIGN KEY (track_id, line_idx) REFERENCES lyric_line(track_id, idx) ON DELETE CASCADE
            );

            CREATE TABLE track_offset (
                track_id         TEXT PRIMARY KEY REFERENCES track(id) ON DELETE CASCADE,
                offset_ms        INTEGER NOT NULL CHECK (offset_ms BETWEEN -2000 AND 2000),
                updated_at       INTEGER NOT NULL
            );

            CREATE TABLE palette_cache (
                artwork_key      TEXT PRIMARY KEY,
                primary_oklab    TEXT NOT NULL,
                highlight_oklab  TEXT NOT NULL,
                secondary_oklab  TEXT NOT NULL,
                is_monochrome    INTEGER NOT NULL,
                created_at       INTEGER NOT NULL
            );

            CREATE TABLE symbol_cache (
                lang             TEXT NOT NULL,
                word             TEXT NOT NULL,
                symbol           TEXT,
                emoji            TEXT,
                source           TEXT NOT NULL,
                score            REAL,
                PRIMARY KEY (lang, word)
            );

            CREATE TABLE lockscreen_probe (
                os_build         TEXT PRIMARY KEY,
                result           TEXT NOT NULL,
                detail           TEXT,
                probed_at        INTEGER NOT NULL
            );

            CREATE TABLE clip_export (
                id               TEXT PRIMARY KEY,
                track_id         TEXT REFERENCES track(id) ON DELETE SET NULL,
                file_path        TEXT NOT NULL,
                duration_s       INTEGER NOT NULL,
                layout           TEXT NOT NULL,
                include_audio    INTEGER NOT NULL,
                created_at       INTEGER NOT NULL
            );
            """)
    }

    /// v2 (M5-T3): sözün ait olduğu kaydın süresi. Önbellek isabeti ±2 sn toleransla kontrol edilir; aynı adlı farklı
    /// sürümün (ör. canlı kayıt) sözleri kullanılmaz (docs/backend_schema.md §2 "Parça kimliği ve süre").
    static func v2(_ db: Database) throws {
        try db.execute(sql: "ALTER TABLE lyrics_document ADD COLUMN duration_ms INTEGER")
    }
}

# Backend & Data Schema — Lirevo

> Lirevo **local-first** bir uygulamadır; kendi sunucusu yoktur. "Backend" burada şunları kapsar:
> 1. Yerel veritabanı (SQLite/GRDB)
> 2. Dosya tabanlı veriler (sahneler, ayarlar)
> 3. Uygulama içi alan modelleri ve olaylar
> 4. Dış servis sözleşmeleri (LRCLIB, iTunes Search)
> 5. Statik olarak barındırılan dosyalar (appcast, capabilities)

---

## 1. Depolama yerleşimi

```
~/Library/Application Support/Lirevo/
├─ lirevo.sqlite              # önbellekler ve parça bazlı veriler
├─ scenes/                  # kullanıcı sahneleri (*.lirevoscene, JSON)
├─ symbols/seed.json        # paketle gelen tohum sözlüğün kullanıcı eklemeleri
└─ diagnostics/             # son teşhis paketleri (maks. 5)

~/Library/Caches/Lirevo/
└─ artwork/                 # küçültülmüş kapaklar (300×300 HEIC), LRU 200 MB

UserDefaults (app.lirevo)
└─ basit tercihler (bkz. §3)
```

- Klasör adları (`Lirevo`) ve UserDefaults alanı (bundle ID) kodda sabit yazılmaz; `AppInfo` üzerinden `PRODUCT_NAME` / `PRODUCT_BUNDLE_IDENTIFIER`'dan türetilir.
- Keychain v1'de kullanılmaz (lisans ve ticari sağlayıcı anahtarı yok).

Kural: Önbellekteki her şey silinebilir olmalı; silindiğinde uygulama yeniden üretir.

## 2. SQLite şeması (GRDB migration v1)

```sql
-- Parça kimliği: kaynaktan bağımsız normalize anahtar
CREATE TABLE track (
    id               TEXT PRIMARY KEY,          -- sha1(norm_artist|norm_title); süre kimliğe girmez
    source           TEXT NOT NULL,             -- 'spotify' | 'music'
    source_track_id  TEXT,                      -- spotify:track:… veya Music persistent ID
    title            TEXT NOT NULL,
    artist           TEXT NOT NULL,
    album            TEXT,
    duration_ms      INTEGER NOT NULL,          -- eşleştirmede ±2 sn tolerans
    norm_title       TEXT NOT NULL,
    norm_artist      TEXT NOT NULL,
    first_seen_at    INTEGER NOT NULL,          -- unix sn
    last_played_at   INTEGER NOT NULL
);
CREATE INDEX idx_track_source ON track(source, source_track_id);

-- Söz belgesi (önbellek)
CREATE TABLE lyrics_document (
    track_id         TEXT PRIMARY KEY REFERENCES track(id) ON DELETE CASCADE,
    status           TEXT NOT NULL,             -- 'found' | 'not_found' | 'unsynced_only'
    provider         TEXT,                      -- 'local' | 'lrclib' (protokol genişletmeye açık)
    provider_ref     TEXT,                      -- örn. LRCLIB id
    language         TEXT,                      -- BCP-47, NLLanguageRecognizer ile
    timing_quality   TEXT,                      -- 'exact' | 'aligned' | 'estimated'
    is_instrumental  INTEGER NOT NULL DEFAULT 0,
    raw_format       TEXT,                      -- 'lrc' | 'elrc' | 'ttml' | 'lyricsfile' | 'plain'
    raw_payload      BLOB,                      -- zlib sıkıştırılmış ham metin
    fetched_at       INTEGER NOT NULL,
    expires_at       INTEGER NOT NULL,          -- found: +90 gün, not_found ve unsynced_only: +3 gün
    duration_ms      INTEGER                    -- v2 (M5-T3): sözün ait olduğu kaydın süresi; isabet ±2 sn
);

-- Ayrıştırılmış satırlar
CREATE TABLE lyric_line (
    track_id         TEXT NOT NULL REFERENCES lyrics_document(track_id) ON DELETE CASCADE,
    idx              INTEGER NOT NULL,
    start_ms         INTEGER NOT NULL,
    end_ms           INTEGER NOT NULL,
    text             TEXT NOT NULL,
    translation      TEXT,                      -- v1.5
    translation_lang TEXT,
    romanized        TEXT,                      -- v1.5
    PRIMARY KEY (track_id, idx)
);

-- Kelime zamanları (exact veya hizalanmış/ tahmini)
CREATE TABLE lyric_word (
    track_id         TEXT NOT NULL,
    line_idx         INTEGER NOT NULL,
    idx              INTEGER NOT NULL,
    start_ms         INTEGER NOT NULL,
    end_ms           INTEGER NOT NULL,
    text             TEXT NOT NULL,
    quality          TEXT NOT NULL,             -- 'exact' | 'aligned' | 'estimated'
    PRIMARY KEY (track_id, line_idx, idx),
    FOREIGN KEY (track_id, line_idx) REFERENCES lyric_line(track_id, idx) ON DELETE CASCADE
);

-- Kullanıcının parça bazlı senkron düzeltmesi
CREATE TABLE track_offset (
    track_id         TEXT PRIMARY KEY REFERENCES track(id) ON DELETE CASCADE,
    offset_ms        INTEGER NOT NULL CHECK (offset_ms BETWEEN -2000 AND 2000),
    updated_at       INTEGER NOT NULL
);

-- Palet önbelleği
CREATE TABLE palette_cache (
    artwork_key      TEXT PRIMARY KEY,          -- sha1(kapak baytları) veya kapak URL'si
    primary_oklab    TEXT NOT NULL,             -- "L,a,b"
    highlight_oklab  TEXT NOT NULL,
    secondary_oklab  TEXT NOT NULL,
    is_monochrome    INTEGER NOT NULL,
    created_at       INTEGER NOT NULL
);

-- Kelime → simge eşleme önbelleği
CREATE TABLE symbol_cache (
    lang             TEXT NOT NULL,
    word             TEXT NOT NULL,             -- küçük harf yüzey biçim (noktalamasız)
    symbol           TEXT,                      -- SF Symbol adı; NULL = eşleşme yok ya da yalnız emoji
    emoji            TEXT,
    source           TEXT NOT NULL,             -- 'embedding' | 'none' (eşik altı); M5-T13'te yalnız gömme sonuçları yazılır, tohum bellekte
    score            REAL,
    PRIMARY KEY (lang, word)
);

-- Kilit ekranı katmanı öz-test sonuçları (OS build başına)
CREATE TABLE lockscreen_probe (
    os_build         TEXT PRIMARY KEY,          -- örn. '25B78'
    result           TEXT NOT NULL,             -- 'ok' | 'failed' | 'disabled_remote'
    detail           TEXT,
    probed_at        INTEGER NOT NULL
);

-- Klip özelliği için dışa aktarma geçmişi (v1.5)
CREATE TABLE clip_export (
    id               TEXT PRIMARY KEY,          -- UUID
    track_id         TEXT REFERENCES track(id) ON DELETE SET NULL,
    file_path        TEXT NOT NULL,
    duration_s       INTEGER NOT NULL,
    layout           TEXT NOT NULL,             -- 'portrait_9_16' | 'square'
    include_audio    INTEGER NOT NULL,
    created_at       INTEGER NOT NULL
);
```

**Parça kimliği ve süre**: Kimlik yalnızca normalize sanatçı + başlıktan üretilir; böylece Spotify ve Müzik arasındaki ±1 sn süre farkları aynı parçayı ayrı kayıtlara bölmez ve `track_offset` korunur. Süre (`duration_ms`) ayrı tutulur; önbellekten söz kullanılırken ve sağlayıcı sonuçları eşleştirilirken ±2 sn tolerans uygulanır. Tolerans dışındaki önbellek kaydı (ör. aynı adlı farklı sürüm) isabet sayılmaz ve zincir devam eder.

**Bakım işi** (açılışta + 24 saatte bir, arka planda):
- `expires_at < now` olan `lyrics_document` kayıtlarını sil (cascade).
- 180 gündür çalınmamış `track` kayıtlarını sil (offset'i olanlar hariç).
- `PRAGMA optimize`.

Uygulama (M1-T4): Bakım `AppDatabase.startMaintenanceSchedule()` ile açılışta hemen, sonra 24 saatte bir çalışır (`Persistence/Maintenance.swift`). Silmeler tek işlemde, `PRAGMA optimize` işlem dışında yapılır. Hata uygulamayı durdurmaz; `persistence` sağlığı `degraded` olur. Zaman alanları unix saniyedir.

**Migration kuralı**: Her şema değişikliği yeni bir GRDB migration'ı (`Persistence/Migrations.swift`, şu an `v1`); yayınlanmış migration değiştirilmez. Önbellek tablolarında uyumsuzlukta tabloyu düşürüp yeniden oluşturmak kabul edilir, `track_offset` asla düşürülmez; bu yüzden GRDB'nin `eraseDatabaseOnSchemaChange` seçeneği kullanılmaz. Yabancı anahtarlar açıktır (cascade'ler buna dayanır).

## 3. UserDefaults anahtarları

| Anahtar | Tip | Varsayılan |
|---|---|---|
| `onboarding.completed` | Bool | false |
| `scene.activeId` | String | `builtin.cinema` |
| `visibility.mode` | String (`always` \| `stageOnly` \| `lockedOnly`) | `always` |
| `display.keepAwake` | Bool | true (çalarken ve bir hedef görünürken; `app_flow.md` §6) |
| `stage.idleMinutes` | Int (0 = kapalı) | 0 |
| `autoHide.fullscreen` / `.videoCall` / `.presentation` | Bool | true |
| `autoHide.customBundleIds` | [String] | [] |
| `power.limitOnBattery` | Bool | true |
| `lyrics.providerOrder` | [String] | `["local","lrclib"]` |
| `lyrics.localFolder` | Bookmark Data | ~/Music/Lyrics |
| `lyrics.style` | String (`visual` \| `fisheye` \| `ship` \| `focus` \| `collage` \| `constellation`; eski `fisheyeVisual` → `fisheye`) | `visual` (M7 sahnelerine kadar masaüstü katmanının stili) |
| `lyrics.preferEmoji` | Bool (sahnedeki `icons.preferEmoji`; M7 sahnelerine kadar) | false |
| `scene.appliedId` | String (canlı ayarlara en son yazılan sahne; M7-T2) | — |
| `lyrics.enabled`, `rim.enabled` | Bool (menü hızlı geçişleri; sahne seçilince sahneden yazılır) | true |
| `rim.animation`, `rim.softFlash`, `rim.flashLimit`, `rim.thickness`, `rim.glow`, `rim.intensity`, `rim.stops`, `rim.ratio`, `motion.beatWeight`, `motion.wordWeight` | Sahnenin canlı kopyası (M7-T2, `SceneApplier`) | Sinema |
| `lyrics.font`, `lyrics.weight`, `lyrics.size`, `lyrics.position`, `color.mode`, `color.saturationBoost`, `color.manual.<rol>` | Sahnenin canlı kopyası (M7-T3) | Sinema |
| `app.language` | String (`system` \| `en` \| `tr`; uygulamanın `AppleLanguages` değerini yönetir) | `system` |
| `shortcuts` | Data (JSON: eylem → `{keyCode, modifiers}` ya da `null` = kaldırıldı; M7-T5) | ui_ux_brief §6.6 varsayılanları |
| `lyrics.screen` | String (ekran UUID'si; Ekranlar sekmesi, M7-T3) | — (ana ekran) |
| `card.show`, `card.position`, `card.size`, `card.controls` | Sahnenin kart ayarlarının canlı kopyası (M7-T1/T2) | `lockedAndStage`, `bottomCenter`, `compact`, true |
| `experimental.lockScreen` | Bool | false |
| `source.pinned` | String? | nil |
| `launchAtLogin` | — (M7-T9: tercih tutulmaz; durum `SMAppService.mainApp.status`'tan okunur, kullanıcı Giriş Öğeleri'nden de değiştirebilir) | kapalı |
| `screens.config` | Data (JSON, ekran UUID → ayar) | {} |

## 4. Sahne (preset) dosya formatı

Dosya uzantısı `.lirevoscene`, UTF-8 JSON. Şema sürümlüdür.

```json
{
  "schema": 1,
  "id": "user.7f3c2a",
  "name": "Gece sürüşü",
  "builtin": false,
  "lyrics": {
    "enabled": true,
    "style": "fisheye",
    "font": "sfProRounded",
    "weight": "semibold",
    "size": "L",
    "position": "center",
    "icons": { "enabled": true, "preferEmoji": false },
    "translation": { "enabled": false, "targetLang": "tr" },
    "romanize": false
  },
  "rim": {
    "enabled": true,
    "animation": "lyricReactive",
    "gradient": { "stops": 2, "ratio": 0.6 },
    "thickness": 12,
    "glow": 55,
    "intensity": 80,
    "softFlash": true,
    "flashLimit": true
  },
  "card": {
    "show": "lockedAndStage",
    "position": "bottomCenter",
    "size": "compact",
    "controls": true
  },
  "color": {
    "mode": "album",
    "saturationBoost": 0.0,
    "manual": {
      "lyric": "#F5F5F7",
      "highlight": "#FF6B9A",
      "secondary": "#8E8E93",
      "rimPrimary": "#FF6B9A",
      "rimSecondary": "#6B8BFF"
    }
  },
  "motion": {
    "beatWeight": 0.7,
    "wordWeight": 0.4,
    "drift": true
  }
}
```

Doğrulama kuralları:
- `style` ∈ `ship | fisheye | visual | focus | collage | constellation` (M7S-T1…T3; eski `fisheyeVisual` Fisheye olarak okunur; simgeler `icons.enabled` ile, 2026-12-13)
- `rim.animation` ∈ `musicSync | lyricReactive | idle | breathe`
- `thickness` 1–120, `glow`/`intensity` 0–100, `ratio` 0–1, `beatWeight`/`wordWeight` 0–1
- Diğer enum değerleri:
  - `font` ∈ `sfProDisplay | sfProRounded | newYork | sfMono`;
  - `weight` ∈ `regular | medium | semibold | bold | heavy`;
  - `size` ∈ `S | M | L | XL`;
  - `lyrics.position` ∈ `center | bottom | bottomLeft | bottomRight`;
  - `card.show` ∈ `never | lockedAndStage | always`;
  - `card.position` ∈ `bottomCenter | bottomLeft | bottomRight`;
  - `card.size` ∈ `compact | wide`;
  - `color.mode` ∈ `album | manual`.
- Sınırlar: `gradient.stops` 1–2, `saturationBoost` −0,5–0,5, elle renkler `#RRGGBB`.
- Bilinmeyen alanlar yok sayılır (ileri uyumluluk); eksik alanlar varsayılanla doldurulur. Yalnız `id` zorunludur.
- Geçersiz değer (sınır dışı sayı, bilinmeyen enum, bozuk renk) dosyayı reddeder ve hata alan yollarını verir (`SceneFileError.invalid(["rim.thickness"])`). Yanlış türde değer ya da JSON olmayan dosya `unreadable` verir.
- `schema` > desteklenen sürüm ise içe aktarma reddedilir (`unsupportedSchema`), kullanıcıya "uygulamayı güncelle" denir. Sürüm, içeriğin geri kalanından önce denetlenir.
- Uygulama (M6-T3, `SceneEngine/Scene.swift`, `SceneStore.swift`):
  - Hazır sahneler `builtin.cinema | builtin.club | builtin.quiet | builtin.focus`, değiştirilemez; çoğaltılınca kullanıcı sahnesi olur.
  - Kullanıcı sahneleri `scenes/<id>.lirevoscene` dosyalarında, kimlikleri `user.<8 hex>`.
  - İçe aktarmada hazır sahne kimliği, `user.` öneki olmayan ya da var olan kimlik yeni kimlik alır; aynı ada " 2", " 3" eklenir.
  - Dışa aktarmada `builtin` her zaman `false` yazılır.
  - Klasördeki bozuk dosya atlanır ve loglanır.

## 5. Alan modelleri (Swift)

```swift
enum PlayerSource: String, Codable, Sendable { case spotify, music }

struct Track: Hashable, Sendable {
    let id: String               // normalize anahtar
    let source: PlayerSource
    let sourceTrackID: String?
    let title: String
    let artist: String
    let album: String?
    let duration: TimeInterval
    let artwork: ArtworkRef?
}

enum ArtworkRef: Hashable, Sendable { case url(URL), data(Data) }

enum PlaybackState: Sendable { case playing, paused, stopped }

// Bir kaynağın tam durumu; kaynaklar bunu `SourceUpdate.snapshot` ile bildirir (NowPlaying/NowPlayingSource.swift).
struct PlayerSnapshot: Sendable { let track: Track?; let sample: PlaybackSample }

struct PlaybackSample: Sendable {
    let position: TimeInterval
    let machTime: UInt64
    let state: PlaybackState
}

enum TimingQuality: String, Codable, Sendable { case exact, aligned, estimated }   // aligned: ayrılmış, v1'de üretilmez (docs/spikes/S4.md)

struct LyricWord: Sendable { let text: String; let start: TimeInterval; let end: TimeInterval; var quality: TimingQuality }
struct LyricLine: Sendable { let index: Int; let start: TimeInterval; let end: TimeInterval; let text: String; var words: [LyricWord]; var translation: String?; var romanized: String? }

struct LyricsDocument: Sendable {
    let trackID: String
    let provider: ProviderID
    let language: String?
    let isInstrumental: Bool
    var lines: [LyricLine]
    var quality: TimingQuality   // belgenin en düşük kalitesi
}

struct ResolvedPalette: Sendable, Equatable {
    var lyric: OKLab; var highlight: OKLab; var secondary: OKLab
    var rimPrimary: OKLab; var rimSecondary: OKLab
}

struct AnalysisFrame: Sendable {
    let time: TimeInterval
    let rms: Float
    let bands: [Float]        // 32 log bant, 0..1 ((dB + 70) / 70; 0 dB = tam ölçekli sinüs)
    let flux: Float
    let beat: Bool
    let beatConfidence: Float
    let tempoBPM: Float?
    let energyRatio: Float    // kısa/uzun pencere
    let isSynthetic: Bool     // SyntheticPulse üretimi mi
}
```

### 5.1 Palet rol eşlemesi

`PaletteExtractor` kapaktan 3 rol çıkarır (`primary`, `highlight`, `secondary`; bkz. `trd.md` §4.3). Sahnenin kullandığı 5 rol (`ResolvedPalette`) bunlardan şöyle türetilir:

| Sahne rolü | Albüm modunda kaynak | Not |
|---|---|---|
| `lyric` | `primary`'nin tonu (hue), OKLab L ≈ 0.95, kroma ≤ 0.03 | Çok açık, neredeyse beyaz; albüm tonunu hafifçe taşır |
| `highlight` | `highlight` | Aktif kelime, ilerleme çubuğu |
| `secondary` | `secondary` | Gelecek/ikincil metin |
| `rimPrimary` | `primary` | Işık gradient'inin 1. rengi; OKLab L < 0,55 ise ton korunarak 0,55'e yükseltilir |
| `rimSecondary` | `highlight` | Işık gradient'inin 2. rengi; aynı alt sınır |

- Kontrast koruyucu (`trd.md` §4.3, `ui_ux_brief.md` §9) eşlemeden **sonra** uygulanır.
- Işık rollerinin alt açıklık sınırı (L ≥ 0,55; kullanıcı kararı 2026-11-30): ekran kenarı ışığında koyu renk ışık vermez; koyu kapaklarda `primary` neredeyse siyah çıkıyordu (M2-T8 gözlemi). Sınır `saturationBoost`'tan sonra uygulanır, metin rollerini etkilemez.
- Monokrom kapakta (`is_monochrome = 1`) `highlight` ve `rimSecondary` sahnenin nötr aksan rengine (sıcak beyaz) düşer.
- Elle renk modunda (`color.mode = "manual"`) beş rolün her biri bağımsız ayarlanır (`color.manual.*`, §4); eşleme uygulanmaz.
- `saturationBoost` albüm modunda yalnız `highlight`, `rimPrimary` ve `rimSecondary` kromasına uygulanır; `lyric` etkilenmez.

## 6. Olay kataloğu (EventBus)

Her olay ayrı bir `BusEvent` tipidir ve yayınlayan servisin modülünde tanımlanır (`trd.md` §3.1). Aşağıdaki adlar o tiplerin adlarıdır (`trackChanged` → `TrackChanged`). Şu an tanımlı olanlar: `Core.HealthChanged`, `NowPlaying.PlaybackChanged`, `NowPlaying.TrackChanged`, `NowPlaying.ArtworkChanged`, `NowPlaying.SeekDetected`, `NowPlaying.TrackOffsetChanged`, `Palette.PaletteReady`, `Analysis.AnalysisFrame` (tampon 8). `playbackChanged` her konum örneğinde değil, yalnız durum/parça/seek/aktif kaynak değişiminde yayınlanır.

| Olay | Yayınlayan | Yük | Tüketenler |
|---|---|---|---|
| `playbackChanged` | NowPlaying | `PlaybackSample`, `Track?` | SceneEngine, VisibilityPolicy, DisplayAwake, AudioTap |
| `trackChanged` | NowPlaying | `Track` | Lyrics, Palette, SceneEngine, ClipBuffer |
| `artworkChanged` | NowPlaying | `Track` (aynı kayıt, kapak geldi/değişti) | Palette, kart |
| `seekDetected` | PlaybackClock | `from`, `to` | SceneEngine |
| `trackOffsetChanged` | NowPlaying (SourceArbiter) | `trackID`, `offset` (sn) | Menü senkron kaydırıcısı |
| `lyricsReady` | Lyrics | `LyricsDocument` | SceneEngine, Translator |
| `lyricsUnavailable` | Lyrics | `trackID`, `reason`, `unsynced: LyricsDocument?` (yalnız `unsyncedOnly`, yavaş kayan belge) | SceneEngine, Menü |
| `paletteReady` | Palette | `trackID?`, `ResolvedPalette`, `ExtractedPalette?` | SceneEngine, menü paneli |
| `analysisFrame` | Analysis | `AnalysisFrame` (≈ 94 Hz) | SceneEngine, ClipBuffer |
| `lockStateChanged` | LockStateMonitor | `isLocked` | VisibilityPolicy, Presentation |
| `screensChanged` | Platform | `[ScreenDescriptor]` | Presentation |
| `screenSleepChanged` | Platform | `isAsleep` | VisibilityPolicy |
| `foregroundAppChanged` | Platform | `bundleID`, `isFullscreen` | VisibilityPolicy |
| `powerBudgetChanged` | PowerGovernor | `PowerBudget` | SceneEngine, Renderer'lar |
| `sceneChanged` | SceneStore | `Scene` | SceneEngine |
| `healthChanged` | Herhangi bir servis | `SubsystemID`, `HealthState` | Sistem Durumu, Menü ikonu |
| `capabilitiesUpdated` | CapabilitiesService | `CapabilitiesUpdated` (bayraklar, mesaj) | Kilit ekranı katmanı, menü mesajı |

## 7. Dış servis sözleşmeleri

### 7.1 LRCLIB
Ücretsiz, anahtarsız, topluluk tabanlı söz veritabanı. `User-Agent` başlığında uygulama adı, sürüm ve iletişim URL'si (`APP_WEBSITE`; hepsi `AppInfo`'dan) gönderilir. Kullanıcının e-postası veya başka kişisel veri gönderilmez.

**Tam eşleşme**
```
GET https://lrclib.net/api/get?artist_name={a}&track_name={t}&album_name={al}&duration={sn}
```
**Arama**
```
GET https://lrclib.net/api/search?track_name={t}&artist_name={a}
```
Beklenen yanıt alanları (kullandıklarımız):
```json
{
  "id": 3396226,
  "trackName": "…",
  "artistName": "…",
  "albumName": "…",
  "duration": 233,
  "instrumental": false,
  "plainLyrics": "…",
  "syncedLyrics": "[00:17.12] …",
  "hasWordSync": true,
  "lyricsfile": "version: '1.0'\n…"
}
```
`lyricsfile` (2026-11 itibarıyla, LRCLIB dokümantasyonunda yok; `docs/spikes/S3.md`): YAML.
```yaml
version: '1.0'
metadata: { title, artist, album, duration_ms, instrumental, language }
lines:
- text: There's a fire starting in my heart
  start_ms: 5180
  end_ms: 9412
  words:            # hasWordSync false ise boş liste
  - text: 'There''s '
    start_ms: 5180
```
- Kelime metinleri sondaki boşluğu içerir; kelimelerin `end_ms`'i yoktur (bir sonraki kelimenin başlangıcı veya satır sonu kullanılır).
- `syncedLyrics` Enhanced LRC kelime etiketi içermiyor (S3'te 0/189); kelime zamanı yalnız `lyricsfile`'dan.
- 404 → bulunamadı.
- Zaman aşımı 4 sn, en fazla 1 yeniden deneme.
- Rate limit (`429`, S3'te ~4 istek/sn hızda görüldü) veya 5xx → sağlayıcı 10 dk `degraded`.
- Not: Uç noktaların ve alanların güncel hâli geliştirme başında LRCLIB dokümantasyonundan doğrulanmalı.

### 7.2 iTunes Search API (kapak yedeği)
```
GET https://itunes.apple.com/search?term={artist}+{title}&entity=song&limit=5
```
Kullanılan alan: `artworkUrl100` (URL'deki `100x100` → `600x600` ile büyütülür). Yalnızca Müzik kapak verisi boş geldiğinde.
- `term` = ilk sanatçı + eklerinden arındırılmış başlık; isteğe bağlı `country` = kullanıcının bölge kodu (sonuç yoksa `country`'siz yeniden denenir; bazı mağazalar boş döner, `docs/spikes/S3.md`).
- Eşleşme: `trackName`/`artistName` normalize eşit ve `trackTimeMillis` ±3 sn. Eşleşme yoksa kapak gösterilmez. Zaman aşımı 4 sn; `User-Agent` = `AppInfo.userAgent`.

### 7.3 Ek söz sağlayıcıları
Depoda ticari veya anahtarlı söz sağlayıcı yoktur. `LyricsProvider` protokolü genişletmeye açıktır; eklenecek bir sağlayıcı yalnız bu protokolü uygular ve ToS'a aykırı uç nokta kullanmaz.

## 8. Statik barındırılan dosyalar

`APP_WEBSITE` alan adında (`https://lirevo.app/`):

### 8.1 `appcast.xml` (Sparkle)
Standart Sparkle 2 appcast; her öğe `sparkle:edSignature`, `sparkle:minimumSystemVersion="14.2"`. Yalnız arm64 derlemesi.

### 8.2 `capabilities.json` (uzaktan kapatma anahtarı)
Ed25519 ile imzalı; imza `capabilities.json.sig` dosyasında. Uygulama yalnızca **kapatma** yönünde uygular.

```json
{
  "schema": 1,
  "issuedAt": "2026-11-07T00:00:00Z",
  "features": {
    "lockScreenBridge": {
      "enabled": true,
      "blockedOSBuilds": ["25C5048a"],
      "blockedAppVersions": []
    },
    "lrclibProvider": { "enabled": true },
    "translation": { "enabled": true },
    "clipExport": { "enabled": true }
  },
  "message": null
}
```
- Alınamaz veya imza geçersizse: yerel varsayılanlar + son geçerli kopya.
- `message` doluysa (örn. kritik hata bilgisi) menüde tek seferlik gösterilir.
- Özellik kuralında `enabled` eksikse `true` sayılır; `blockedOSBuilds`/`blockedAppVersions` tam eşleşmeyle karşılaştırılır.
- `issuedAt` zorunlu sayılır: eldeki geçerli kopyadan eski (ya da tarihsiz) dosya, imzası doğru olsa da reddedilir (geri sarma koruması).
- `.sig`: Ed25519 imzasının (dosyanın ham baytları üzerinde) Base64 metni. Dosyadaki tek bir boşluk değişse yeniden imzalanır.
- `message` düz metindir, 300 karakterde kesilir; kullanıcı kapatınca aynı mesaj bir daha gösterilmez.
- `minAppVersion` kaldırıldı (M8-T3): anlamı belirsizdi. Kapatma dosyası her sürüme uygulanır, güncelleme eşiği Sparkle'ın işi, sürüme özel kapatma `blockedAppVersions` ile. Dosyada bulunursa yok sayılır.
- Adres ve açık anahtar `Config/App.xcconfig`: `APP_CAPABILITIES_URL`, `APP_CAPABILITIES_PUBLIC_KEY`. İkisi de dolu değilse servis kapalı, istek yapılmaz.
- Barındırma: `site/` klasörü GitHub Pages'ten `https://lirevo.app`'te yayınlanır (`.github/workflows/site.yml`; alan adı kullanıcının, 2026-12-26). Yayından önce `Tools/Capabilities/verify_site.sh` imzayı uygulamaya gömülen anahtarla doğrular.
- İmzalama: `swift -suppress-warnings Tools/Capabilities/capabilities.swift keygen | sign <dosya> | verify`. Gizli anahtar yalnız Keychain'de.

## 9. Gizlilik envanteri

| Veri | Nerede | Dışarı gider mi? |
|---|---|---|
| Parça adı, sanatçı, albüm, süre | SQLite | Evet, yalnız LRCLIB/iTunes sorgusunda |
| Söz metni | SQLite | Hayır |
| Ses | Bellek (gerçek zamanlı) | Hayır. Klipte isteğe bağlı, yerel dosyaya |
| Kullanım analitiği | — | Toplanmaz |
| Teşhis paketi | Yalnız kullanıcı kopyalarsa | Kullanıcı kendisi paylaşır; parça adları maskeli |

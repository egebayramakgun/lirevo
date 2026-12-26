# TRD — Lirevo Teknik Gereksinimler

> PRD'deki özelliklerin nasıl inşa edileceği. Ana ilke: **her alt sistem bağımsız başarısız olabilir, uygulama asla bozulmaz.**

---

## 1. Teknoloji yığını

| Katman | Seçim | Not |
|---|---|---|
| Dil | Swift 6 (strict concurrency) | `actor` tabanlı servisler |
| UI | SwiftUI + AppKit | `MenuBarExtra(.window)`, ayar penceresi SwiftUI; overlay pencereleri AppKit `NSPanel` |
| Render | Metal (`CAMetalLayer`) + SwiftUI | Işık çerçevesi ve bütün söz stilleri saf Metal (Visual M8-T1'de taşındı; SwiftUI yolu yedek). **Shader yerleşimi (kullanıcı kararı, 2026-11-30, "karma")**: saf Metal shader'lar `Rendering` paketinde Swift metni olarak durur ve çalışma zamanında bir kez derlenir (`MTLDevice.makeLibrary(source:)`); `swift test` ve CI'da Metal Toolchain gerekmez, GPU testleri paket testlerinde koşar. SwiftUI `[[stitchable]]` shader'ı gerekirse `.metal` dosyası olarak uygulama hedefine girer ve CI'ya Metal Toolchain adımı eklenir; M5-T10'dan sonra böyle bir shader yok (Fisheye SwiftUI `distortionEffect` yolu CPU ölçütünü karşılamadı, Metal'e geçildi — kullanıcı kararı 2026-12-02, `docs/manual_tests/M5.md`) |
| Ses | Core Audio process tap (`CATapDescription`, macOS 14.2+) | Ekran kaydı izni gerektirmez |
| DSP | Accelerate / vDSP | FFT, spektral akı |
| Dil işleme | NaturalLanguage (`NLEmbedding`, `NLTokenizer`), `CFStringTokenizer` | Sembol eşleme, hece, romanizasyon |
| Çeviri | Translation framework (macOS 15+) | 14.x'te özellik gizlenir |
| Depolama | SQLite (GRDB) + JSON dosyaları + `UserDefaults` | Bkz. `backend_schema.md` |
| Ağ | `URLSession` async/await | Sadece LRCLIB, iTunes Search (kapak yedeği), capabilities, Sparkle appcast |
| Güncelleme | Sparkle 2 (EdDSA imzalı appcast) | |
| Kısayol | Carbon `RegisterEventHotKey` sarmalayıcı | İzin gerektirmez |
| Otomasyon | App Intents | Shortcuts entegrasyonu. M7-T6: 5 eylem (`Lirevo/Intents/LirevoIntents.swift`): Sahne Seç (sahne varlığı ve sorgusu), Sahne Modu (aç, kapat, aç/kapat), Kenar Işığı, Söz Stilini Değiştir (Ship, Fisheye, Visual ya da sıradaki), Söz Senkronunu Ayarla (±2000 ms ya da sıfırla). İlk dördü Siri/Spotlight ifadeli hazır kestirme (`AppShortcuts.xcstrings`, TR/EN). Kapalı uygulamayı Kestirmeler arka plan süreci olarak açar (olay ve ekran saati yok, 30 sn sonra kapatılır); `IntentRelaunch` eylemden sonra uygulamayı normal yoldan yeniden başlatır. Kestirmeler takım kimliği olmayan (ad-hoc) derlemeye bağlanmaz. Eylemler `IntentBridge` üzerinden menü ve kısayolların yollarını kullanır; uygulama kapalıysa sistem başlatır, ortam 3 sn içinde kurulmazsa "hazır değil" hatası. |
| Video | AVFoundation (`AVAssetWriter`) | Klip dışa aktarma (v1.5) |
| Test | Swift Testing + XCTest (UI), snapshot testleri | Snapshot için `ImageRenderer` tabanlı kendi küçük karşılaştırıcımız; üçüncü taraf kütüphane yok |
| Mimari | Yalnız `arm64` | `ARCHS = arm64`, `EXCLUDED_ARCHS = x86_64` |
| Min. OS | macOS 14.2 | Liquid Glass `if #available(macOS 26, *)` |

## 2. Dağıtım ve güvenlik modeli

- Ürün adı, bundle ID ve web sitesi tek yerde: `Config/App.xcconfig` (`PRODUCT_NAME = Lirevo`, `PRODUCT_BUNDLE_IDENTIFIER = app.lirevo`, `APP_WEBSITE = https://lirevo.app`). Geliştiriciye özel `DEVELOPMENT_TEAM` git dışındaki `Config/Local.xcconfig` içinde (örnek: `Config/Local.xcconfig.example`). Kod ve metinler adı `Bundle.main`/`AppInfo` üzerinden okur.
- Developer ID imzası, Hardened Runtime, `notarytool` ile notarization, dmg.
- **Sandbox kapalı** (Apple Events ve deneysel kilit katmanı nedeniyle). App Store hedefi yok.
- Entitlements: `com.apple.security.automation.apple-events`.
- Info.plist:
  - `LSUIElement = YES` (Dock ikonu yok)
  - `NSAppleEventsUsageDescription`
  - `NSAudioCaptureUsageDescription` (sistem sesi yakalama açıklaması; Xcode'daki güncel anahtar adını doğrula)
  - `LSMinimumSystemVersion = 14.2`
  - İzin açıklamalarında ürün adı geçmez (lokalize `InfoPlist.xcstrings` build değişkeni çözmez); metinler "Bu uygulama…" diye başlar.
- Ağ trafiği yalnızca HTTPS; kullanıcı verisi URL parametresine konmaz (parça adı/sanatçı istisnadır: bunlar LRCLIB sorgusu için zorunludur ve kişisel veri değildir).

## 3. Modül mimarisi

Xcode projesi + yerel Swift Package (`LirevoKit`) içinde modüller. Bağımlılık yönü yukarıdan aşağıya; alt modüller üsttekileri bilmez.

Yerelleştirme: Kullanıcıya görünen metin içeren her `LirevoKit` modülü kendi `Localizable.xcstrings` dosyasını taşır ve `Bundle.module` ile okur (TR + EN).

```
App (Lirevo.app)
 ├─ AppShell          MenuBarExtra, ayar penceresi, onboarding, AppCoordinator
 ├─ Presentation      OverlayWindowManager, PresentationHost'lar, VisibilityPolicy
 │   └─ LockScreenBridge   (ayrı target, private API, opsiyonel yüklenir)
 ├─ Rendering         RimLightRenderer, LyricsRenderer (4 stil), GlassCard
 ├─ SceneEngine       Scene, SceneState, FrameClock, Parametre karıştırıcı
 ├─ Analysis          AudioTap, FFTAnalyzer, BeatTracker, OnsetDetector, SyntheticPulse
 ├─ Lyrics            LyricsProvider zinciri, Parser'lar, WordTimingEstimator
 ├─ Palette           ArtworkLoader, PaletteExtractor
 ├─ NowPlaying        SpotifySource, MusicSource, PlaybackClock, SourceArbiter
 ├─ Language          SymbolMapper, Translator, Romanizer
 ├─ Platform          PowerGovernor, LockStateMonitor, DisplayAwake, ForegroundAppMonitor, Hotkeys
 ├─ Services          CapabilitiesService, UpdateService
 ├─ Persistence       AppDatabase (GRDB), Migrations, Maintenance, StorageLocations, PresetStore, SettingsStore
 ├─ Core              Modeller, EventBus, Logger, FeatureFlags, Health, AppInfo
 └─ CAtomics          C hedefi: stdatomic sarmalayıcıları (kilitsiz halka arabellek indeksleri)
```

### 3.1 Olay omurgası (EventBus)
- `AsyncStream` tabanlı, tipli olaylar. Her servis yalnız kendi olaylarını yayınlar.
- Olaylar ve yükleri `backend_schema.md` §6'da.
- Kural: Bir tüketici hata verirse yalnızca kendisi `degraded` olur, akış devam eder.
- Uygulama (`Core/EventBus.swift`, M1-T3):
  - Her olay `BusEvent` protokolüne uyan ayrı bir tiptir ve **yayınlayan servisin modülünde** tanımlanır (ör. `NowPlaying.TrackChanged`). `Core` yalnız ortak `HealthChanged`'i tanımlar. Abonelik tipe göredir: `bus.subscribe(to: TrackChanged.self)`.
  - Her abone kendi `AsyncStream`'ini alır, tampon politikası `bufferingNewest(Event.bufferLimit)` (varsayılan 64). Yavaş abone yalnız kendi eski olaylarını kaybeder; düşen olaylar `droppedEventCount` ile sayılır. Yüksek frekanslı olaylar (`AnalysisFrame`) küçük `bufferLimit` seçer.
  - Tek yayıncının olayları her aboneye sırayla ulaşır; eşzamanlı yayıncılar arasında sıra garantisi yoktur. Geçmiş olaylar yeni aboneye tekrar oynatılmaz.
  - Abonelik, tüketen görev iptal edilince veya akışa son referans bırakılınca kalkar.
  - İç durum `OSAllocatedUnfairLock` ile korunur; bu yüzden gerçek zamanlı ses iş parçacığından yayın yapılmaz (ses verisi halka arabellekten ayrı bir kuyrukta okunup oradan yayınlanır).

### 3.2 Sağlık (Health) modeli
Her servis bir `HealthReporting` protokolü uygular:

```swift
enum HealthState: Sendable { case ok, degraded(reason: String), unavailable(reason: String), disabled }
protocol HealthReporting: Sendable {
    var id: SubsystemID { get }
    var health: HealthState { get async }
}
```
Sistem Durumu paneli bunları listeler. `unavailable` bir alt sistem, sahne motoruna "bu girdi yok" bilgisini verir; motor yedek davranışa geçer.

### 3.3 Feature flags
- Yerel varsayılanlar (`FeatureFlags.default`) + uzaktan `capabilities.json` (yalnızca kapatabilir, açamaz; fail-open değil fail-safe: uzak dosya alınamazsa yerel varsayılan geçerli).
- Kritik bayraklar: `lockScreenBridge`, `lrclibProvider`, `translation`, `clipExport`, `symbolMapperML`.
- Yerel varsayılanlar yalnız tamamlanmış özellikleri açar: şu an `lrclibProvider`, `symbolMapperML`, `lockScreenBridge` (M9-T5; kullanıcı ayrıca açar). `translation` (M10-T1) ve `clipExport` (M10-T3/T4) kendi görevleri bitince açılır.
- Uzak kural: Bayrak açık kalır ⇔ yerelde açık ∧ uzakta `enabled ≠ false` ∧ OS build `blockedOSBuilds`'te değil ∧ uygulama sürümü `blockedAppVersions`'ta değil. Bilinmeyen özellik adları ve anahtarlar yok sayılır; `schema` desteklenenden büyükse dosya hiç uygulanmaz; bozuk veri yerel varsayılanlara düşer (`Core/FeatureFlags.swift`).
- Bayraklar "özellik bu sürümde kullanılabilir mi" sorusunu yanıtlar; kullanıcı tercihi (ör. `experimental.lockScreen`) ayrıca gerekir.

## 4. Alt sistem tasarımları

### 4.1 NowPlaying

**Kaynaklar** (ölçümler: `docs/spikes/S2.md`)
- `SpotifySource`: `DistributedNotificationCenter` → `com.spotify.client.PlaybackStateChanged`. Bildirim `Playback Position`, `Track ID`, `Duration` (ms) taşır; doğrudan konum örneği olarak kullanılır, ardından teyit snapshot'ı alınır. Seek bildirim üretmez, yoklamayla yakalanır. Kapak `artwork url of current track` (`i.scdn.co` HTTPS URL'si).
- `MusicSource` (`MusicDriver`): `com.apple.Music.playerInfo` bildirimi konum ve kalıcı kimlik taşımaz; yalnız tetikleyicidir → snapshot. İlk bildirim gecikmesiz okuma tetikler; 150 ms içindeki kopyalar pencere sonunda tek ek okumaya iner (`Coalescer`). Müzik komut → bildirim arası ~260 ms sürer (Spotify ~35 ms); kabul ölçütü bildirimden sonraki algılama süresine uygulanır (`docs/manual_tests/M2.md`). Parça kimliği `persistent ID`; `fast forwarding`/`rewinding` durumları `playing` sayılır; süre saniye. Script içindeki `try` blokları `-1712`/`-1743` hatalarını yutmaz, yeniden fırlatır.
- **Kapak eşzamansız çözülür** (`PlayerDriver.resolveArtwork`): parça kapaksız hemen yayınlanır, kapak gelince aynı konum örneğiyle yeniden yayınlanır. Müzik'te sıra: `raw data of artwork 1 of current track` (yalnız JPEG/PNG/TIFF imzalı, ≤ 20 MB; okuma sonrası parça kimliği yeniden doğrulanır) → yoksa iTunes Search (`ITunesArtworkLookup`): sonuç ancak normalize sanatçı ve başlık eşleşir ve süre ±3 sn içindeyse kabul edilir; yalnız `https` ve `*.mzstatic.com`; önce kullanıcının mağazası, sonuç yoksa varsayılan mağaza. Spotify'da kapak URL'si parça script'iyle birlikte gelir.
- Okuma yolu **NSAppleScript**: derlenmiş script nesneleri yeniden kullanılır, tek çağrıda `{player state, player position, kimlik}` okunur (ölçülen ~30 ms); parça bilgisi (ad, sanatçı, albüm, süre, kapak) yalnız kimlik değişince ayrı script'le okunur. ScriptingBridge kullanılmaz: izin reddinde hata vermeden boş değer döndürüyor. Uygulama kapalıysa asla script gönderilmez (önce `NSRunningApplication` kontrolü; script'ler `application id` ile hedeflenir, `activate`/`launch` içermez).
- **Script iş parçacığı** (`AppleScriptRunner`, `SerialThreadExecutor`): `NSAppleScript` derlendiği iş parçacığına bağlıdır (başka iş parçacığında `-1751`) ve süreç genelinde aynı anda tek iş parçacığından kullanılabilir. GCD seri kuyruğu aynı iş parçacığını garanti etmez; bu yüzden **bütün oynatıcılar tek bir özel `Thread` paylaşır**. Çağıran 750 ms'de `timedOut` alır (ana iş parçacığı asla beklemez); script'ler ayrıca `with timeout of 1 seconds` ile sarılır, böylece yanıt vermeyen oynatıcı ortak iş parçacığını en fazla ~1 sn tutar. Her oynatıcının aynı anda tek script'i olur; öncekisi bitmeden gelen çağrı kuyruğa girmeden `timedOut` döner. Yanıt bekleyen Apple Event'ler ana olay döngüsünün dönmesini gerektirir.
- **Ortak yoklama mantığı** (`PolledPlayerSource` + oynatıcıya özgü `PlayerDriver`): çalarken 1 sn, duraklatılmış/durmuşken 5 sn; parça değişimini izleyen ilk teyit okuması 250 ms sonra; bildirim, açılış veya `refresh()` beklemeyi keser. Oynatıcı kapalıyken yoklama tamamen durur (sağlık `ok`: kapalı oynatıcı hata değildir). Hata kodları: `-1743` → `permissionDenied`, `-600`/`-609` → `playerNotRunning`, `-1712` → `timedOut`, `-1728` (parça yok) → parçasız durum.
- Apple Event yoklaması ana iş parçacığını asla bekletmez ve ana iş parçacığı da script kuyruğunu `sync` ile beklemez (S4'te kilitlenme). Menü çubuğu uygulaması penceresizken App Nap zamanlayıcıları kısar; çalma sırasında `ProcessInfo.beginActivity(.userInitiated)` tutulur (`docs/spikes/S4.md`).
- İzin durumu `AEDeterminePermissionToAutomateTarget` ile (`NowPlaying/AutomationPermission.swift`): kaynak, erişimi doğrulanana kadar her okumadan önce `askUserIfNeeded: false` ile sorgular (istem açmaz) ve izin yoksa **hiç script göndermez**; böylece uygulama açılışında kontrolsüz istem çıkmaz. Durumlar: `granted`, `denied` (`-1743`), `notDetermined` (`-1744`), `targetNotRunning` (`-600`). **Hedef süreç kimliğiyle (PID) adreslenir:** paket kimliğiyle adreslenince çağrı Spotify'da hiç dönmüyor (macOS 27.2.1; Finder'da dönüyor), PID ile ~90 ms. Sorgu aktörün dışında, ayrı iş parçacığında ve 2 sn zaman aşımıyla yapılır; zaman aşımında durum `unknown` sayılır, script gönderilmez ve hata sayacına işlenir. İstem yalnız kullanıcı eylemiyle (onboarding / Sistem Durumu "İzin ver…") `PolledPlayerSource.requestAccess()` ile açılır; bu çağrı ayrı bir iş parçacığında, istem açık kaldığı sürece bekler (ölçülen 19,7 sn) ve zaman aşımı sayacının dışındadır. Oynatıcı kapalıyken istek yapılmaz (oynatıcı açılmaz).
- Uygulama paketi: `NSAppleEventsUsageDescription` (`Config/Info.plist`, çeviri `Lirevo/InfoPlist.xcstrings`, ürün adı geçmez) ve hardened runtime yetkisi `com.apple.security.automation.apple-events` (`Config/Lirevo.entitlements`). İkisi olmadan Apple Event'ler istem açılmadan reddedilir.

**Kaynak protokolü** (`NowPlaying/NowPlayingSource.swift`)
- `NowPlayingSource: HealthReporting`: `start()`, `stop()`, `updates() -> AsyncStream<SourceUpdate>` (`.snapshot(PlayerSnapshot)` / `.unavailable`; yeni abone son durumu hemen alır), `refresh()`, `send(PlaybackCommand)`.
- Kaynaklar EventBus'a doğrudan yayın yapmaz; `PlaybackChanged` / `TrackChanged` olaylarını `SourceArbiter` aktif kaynaktan üretir.
- `Track.id` = `Core.TrackIdentity.trackID` (normalizasyon kuralları §4.2). "Aynı kayıt" karşılaştırması: aynı oynatıcıda oynatıcı kimliği, aksi halde kimlik + süre ±2 sn.
- `MockSource`: sanal zamanlı senaryo (`MockTimeline`); testlerde `advance(to:)` ile deterministik, demoda `run()` ile gerçek zamanlı. Zaman tabanı `Core.HostTime` (mach).

**PlaybackClock**
- Pozisyon örneği: `(position, machTime)`. Tahmin: `pos = sample.pos + (now - sample.machTime) * rate`.
- Çalarken 1 sn'de bir, olay geldiğinde anında yeniden örnekle.
- Sapma `|tahmin - örnek| > 300 ms` → seek kabul et, sert atla, `SeekDetected` yayınla. Aksi halde 250 ms'de lineer kayma ile düzelt (görsel sıçrama olmasın). Gösterilen konum geriye gitmez: saat 250 ms'den fazla öndeyse (250–300 ms arası) kayma süresi fark kadar uzar.
- Durum değişiminde (çal ↔ duraklat) ve duraklatılmışken örnek sert alınır; parça değişiminde saat sıfırlanır (seek olayı yok). Sırası geçmiş örnek yok sayılır. Konum `[0, süre]` aralığına kırpılır.
- Parça başına kullanıcı offset'i (`track_offset`, ±2 sn, kısayolla ±100 ms) yalnız söz konumuna eklenir (`Reading.lyricsPosition`); kalıcılık `AppDatabase.trackOffset` / `setTrackOffset` (0 kaydı siler), parça satırı `recordTrackPlayed` ile yazılır.
- `PlaybackClock` aktör değildir: her karede eşzamanlı okunur, durum `OSAllocatedUnfairLock` ile korunur.

**SourceArbiter** (`NowPlaying/SourceArbiter.swift`)
- Seçim: (1) sabitlenen kaynak (`source.pinned`) varsa aktif odur; kapalıyken parça gösterilmez. (2) Aksi halde çalan kaynaklar arasında durumu en son değişen. (3) Hiçbiri çalmıyorsa mevcut aktif (parçası duruyorsa) korunur; yoksa parçası olan, durumu en son değişen. "Durum değişikliği" = çalma durumu, parça (farklı kayıt) veya erişilebilirlik değişimi; sıradan konum örnekleri sayılmaz, duraklatılmış oynatıcı çalan oynatıcının yerini alamaz.
- Yayın: aktif kaynağın her örneği `PlaybackClock`'a gider; EventBus'a yalnız anlamlı değişiklikler yayınlanır: `PlaybackChanged` (durum, parça, seek, aktif kaynak değişimi; kaynak yoksa `stopped`, parçasız), `TrackChanged` (farklı kayıt), `ArtworkChanged` (aynı kayıt, kapak geldi). Kare başına konum için tüketiciler saati okur.
- Komutlar (`send`, `refresh`) aktif kaynağa gider.
- Senkron düzeltmesi: parça değişince saat düzeltmesi 0'lanır, `TrackOffsetStore`'dan (uygulama katmanında `AppDatabase` uyarlaması) kayıtlı değer yüklenir; `setUserOffset` / `nudgeUserOffset` saate uygular ve çalan parçaya kaydeder. Her değişim (sıfırlama, kayıtlı değer, kullanıcı ayarı) `TrackOffsetChanged` olarak yayınlanır; menü kaydırıcısı bunu parça kimliğiyle eşleyerek gösterir (olay parça değişiminden önce de gelebilir).

**Hata/yedek**
- Automation izni yok → `unavailable` (`automationRequired`: henüz sorulmadı; `automationDenied`: reddedildi), script gönderilmez; izin durumu 5 sn'de bir istem açmadan yeniden sorgulanır ve izin verilince kaynak kendiliğinden toparlanır. Bildirimdeki veriler izin yokken parça göstermek için kullanılmaz (ürün kararı, `docs/spikes/S2.md`). Sistem Durumu'nda "İzin ver" (Sistem Ayarları > Gizlilik > Otomasyon derin bağlantısı).
- Script zaman aşımı/hatası 3 kez üst üste → kaynak `degraded` (`timeouts`), üstel geri çekilme: 10, 20, 40 … en fazla 160 sn; bu sürede script gönderilmez ve bildirim içeriği kullanılmaz. İlk başarılı okuma her şeyi sıfırlar.

### 4.2 Lyrics

**Sağlayıcı protokolü**
```swift
protocol LyricsProvider: Sendable {
    var id: ProviderID { get }
    var priority: Int { get }
    func fetch(_ query: TrackQuery) async throws -> LyricsDocument?
}
```

**Zincir (sırayla, ilk başarılı kazanır)**
1. `LocalFileProvider` — `~/Music/Lyrics` ve kullanıcının seçtiği klasör; `.lrc`, Enhanced LRC (`<mm:ss.xx>` kelime etiketleri), `.ttml` (kelime `span` zamanları). M5-T4: önbellekten **önce** sorulur ve sonucu önbelleğe yazılmaz (`skipsCache`). Böylece eklenen ya da düzenlenen dosya hemen geçerli olur. İlk tasarımda önbellek öndeydi; o sırayla, önbellekte LRCLIB sözü olan bir şarkıya eklenen dosya 90 gün görünmezdi.
2. `CacheProvider` (SQLite, pozitif sonuç 90 gün, negatif sonuç 3 gün TTL)
3. `LRCLIBProvider` (M5-T5, `Lyrics/LRCLIBProvider.swift`). Adımlar ilk zamanlı sonuçta durur:
   1. `GET /api/get` ham meta veriyle (sanatçı, parça, albüm, süre).
   2. Ad normalize edilince değiştiyse aynı istek normalize değerlerle.
   3. Yoksa `GET /api/search` (normalize ad) + puanlama.

   Sonuç ve hata kuralları:
   - **`get` sonucu:** süresi ±3 sn dışındaysa kabul edilmez.
   - **Sonuç biçimi:** `hasWordSync` ise `lyricsfile` (exact); ayrıştırılamazsa `syncedLyrics`. Yalnız `plainLyrics` varsa senkronsuz yedek olarak tutulur ve sonraki adımlar zamanlı söz için yine denenir. `instrumental` → enstrümantal.
   - **Hatalar:**
     - Zaman aşımı ve 5xx bir kez yeniden denenir.
     - 429 ve (yeniden denemeden sonra) 5xx → 10 dk `degraded`: istek gönderilmez, `rateLimited` fırlatılır; Sistem Durumu `lyrics.lrclib`.
     - Ağ yokluğu kısıtlamaz.
   - **İstek:** sorgudaki `+` ayrıca kodlanır (`Florence + The Machine`).
4. Sonuç yok → `.none` (söz katmanı gizlenir)

Yerel dosyalar (M5-T4, `Lyrics/LocalFileProvider.swift`):
- Klasörler: seçilen klasör (`lyrics.localFolder`, yer imi; sandbox kapalı olduğu için güvenlik kapsamı gerekmez, yer imi taşınan klasörü de bulur) ve `~/Music/Lyrics`; yalnız var olanlar.
- Uzantılar `.lrc`, `.elrc`, `.ttml`, `.xml`. Biçim uzantıdan belirlenir: zamansız `.lrc` bozuk sayılır.
- Tarama sınırları: en çok 4 alt düzey, 5000 dosya, dosya başına 1 MB. Gizli klasörler atlanır.
- Eşleşme dosya adından (normalize): `Sanatçı - Başlık`, `Başlık - Sanatçı`, `Başlık`; baştaki parça numarası yok sayılır.
  - Sanatçı dosya adında, `[ar:]` etiketinde ya da üst klasör adında varsa eşit olmalı.
  - `[length:]` varsa süre ±3 sn.
- Birden çok aday: kelime zamanlı > satır zamanlı; sanatçısı doğrulanmış > doğrulanmamış; daha sığ yol.
- Kodlama: UTF-8, BOM'lu UTF-16, değilse Windows-1252.

Zincir kuralları (M5-T3, `Lyrics/LyricsChain.swift`, `CacheProvider`):
- İlk **zamanlı** sonuç (ya da enstrümantal parça) kazanır. Senkronsuz sonuç akılda tutulur; sonraki sağlayıcılar zamanlı söz için yine denenir. Hiçbiri yoksa sonuç `unsyncedOnly`.
- Sağlayıcının ham sözü ayrıştırılamazsa o sağlayıcı "yok" sayılır.
- Sağlayıcı sözleşmesi: `nil` = bu kaynakta yok (kesin); hata = denenemedi (`LyricsProviderError`: `network`, `rateLimited`, `server`).
- **Hata veren sağlayıcı varken** "bulunamadı" ve "senkronsuz" önbelleğe yazılmaz. Süresi dolmuş olumlu (ya da senkronsuz) kayıt varsa o kullanılır (`staleCache`).
- İptal yayılır, önbelleğe yazılmaz.
- Önbellek: `lyrics_document`'e ham söz (zlib), biçim, sağlayıcı, dil, kalite, süre yazılır; okurken yeniden ayrıştırılır (ms mertebesi). Ayrıştırılamayan kayıt isabet sayılmaz.
  - TTL: bulundu 90 gün; bulunamadı ve senkronsuz 3 gün (senkronsuz söz sonradan zamanlı eklenebilir).
  - Kayıttaki süre sorgudan ±2 sn'den fazla farklıysa isabet sayılmaz (v2 `duration_ms`).
  - `lyric_line`/`lyric_word` tabloları v1'de yazılmaz: belge her seferinde ham sözden kurulur (ayrıştırma + tahmin ms mertebesinde). Tablolar çeviri ve okunuş (v1.5) için ayrılmıştır (M5-T6 kararı).
- HTTP: `HTTPFetch` soyutlaması (yalnız HTTPS, çerezsiz, `User-Agent` = `AppInfo.userAgent`, 4 sn zaman aşımı); testler sahte yanıt verir.

Ticari sağlayıcı uygulanmaz. `LyricsProvider` protokolü, ileride eklenecek sağlayıcılar için genişletmeye açık tutulur.

**Eşleştirme normalizasyonu**
- Başlıktan temizle (M5-T2, `Core/TrackIdentity.swift`, 100 vakalık tablo testi `NormalizationTableTests`): yalnız **aynı kaydı** gösteren süsler silinir.
  - Silinenler: remaster, radyo/tekli/albüm sürümü, mono/stereo, explicit/clean, bonus/deluxe, canlı, film/dizi kaynağı (`(From "Frozen")`, ` - From …`), konuk sanatçı (`feat.`/`ft.`/`with`), yapımcı (`prod.`). Hem `( )` hem `[ ]` hem tam genişlikli `（ ）` parantezler.
  - **Korunanlar** (farklı kayıt ya da adın parçası): remix, akustik, enstrümantal, `(Taylor's Version)`, `Square (2017)`, `사계 (Four Seasons)`; `Live`, `Clean`, `From the Start` gibi adın kendisi olan kelimeler.
  - Aynı adlı versiyonları süre (±2 sn) ayırır.
- Sanatçı: ilk sanatçı. Ayraçlar `feat`/`ft`/`featuring`, `&`, `,`, `x`/`×`, `with`, `vs.`, `;`, `、`, `/`. Grup adları da bölünür (`Simon & Garfunkel` → `Simon`). Kimlik için tutarlılık yeter: Spotify `A, B`, Müzik `A & B` verir ve ikisi aynı kimliğe düşer.
- Arama puanlaması için biçimler: `titleVariants` (temizlenmiş, parantez dışı, parantez içi) ve `artistVariants` (tam ad, ilk sanatçı, parantez dışı/içi). Böylece `Jesse & Joy` aday sanatçısı tam adla da karşılaştırılır.
- Parça kimliği süreden bağımsızdır: `sha1(norm_artist|norm_title)` (bkz. `backend_schema.md` §2). Süre ayrı alan olarak tutulur.
- Süre toleransı ±2 sn (önbellek ve sağlayıcı eşleştirmesinde). Arama adaylarında |Δsüre| > 3 sn (tolerans + yuvarlama payı) olan aday puanlanmadan elenir; aksi halde başlık ve sanatçı tam eşleşen farklı bir versiyonun (ör. canlı kayıt) sözleri kabul edilir (`docs/spikes/S3.md`).
- Kalan adaylar için puan = başlık benzerliği (0.5) + sanatçı (0.3) + süre yakınlığı (0.2), eşik 0.75. Benzerlik tam metin, parantez dışı ve parantez içi parçalardan en yükseğiyle hesaplanır (`IU (아이유)`, `Through the Night (밤편지)` gibi alternatif yazımlar için).

**Kelime zamanlaması**
- `exact`: Kaynak kelime zamanı verdiyse olduğu gibi (Enhanced LRC, TTML veya LRCLIB `lyricsfile`; S3'te, 2026-11, LRCLIB isabetlerinin %10'u; M5-T5 ölçümünde, 2026-12, %62'si).
- `estimated` (WordTimingEstimator, M5-T6, `Lyrics/WordTimingEstimator.swift`, `Syllables.swift`):
  - Satır penceresi `[t_i, t_{i+1})`. Boş LRC satırı (sessiz aralık) önceki satırı bitirir. Son satırda `t_i + min(8 sn, 0.45 sn × hece)`, parça süresini aşmaz.
  - Satır sonunda %12 nefes payı.
  - Kelime ağırlığı = hece sayısı + noktalama sonrası duraklama ağırlığı 0.5. Hece sayımı dil duyarlı:

    | Dil | Kural |
    |---|---|
    | Türkçe | Ünlü sayısı; Türkçe yerel ayarıyla küçültme (İ → i) |
    | İspanyolca | Ünlü grupları; iki güçlü ünlü ayrı hece, vurgulu í/ú ikili ünlüyü böler, sondaki y ünlüyle birleşir |
    | İngilizce | Ünlü grupları; kelime başı y ünsüz; sessiz -e (`-le` hariç), -es (s/x/z/ch/sh/ce/ge sonrası hariç), -ed (t/d sonrası hariç) düşülür |
    | CJK | Karakter; küçük kana öncekine katılır |
    | Diğer | Ünlü grupları |

    Rakam başına 1 hece (en çok 4).
  - Kelimeler boşlukla ayrılır. Boşluksuz Japonca/Çince satırlar karakterlere bölünür; küçük kana, `ー` ve noktalama öncekine katılır. Korece boşlukla yazıldığı için kelime kalır.
  - Dil: kaynak verdiyse o, yoksa `NLLanguageRecognizer` (en az 20 harf, güven ≥ 0,5).
- `aligned` (OnsetAligner): **v1'de uygulanmaz.** M0-S4'te spektral akı onset'leri kelime başlangıçlarını ayırt etmedi (denk gelme %56, rastlantı ~%51; hizalanmış hata 631 ms, tahmin 642 ms; `docs/spikes/S4.md`). Kalite değeri şemada ayrılmış kalır. v1'de `exact` dışındaki her şey `estimated`'dır; tahmincinin ölçüt verisi S4 korpusudur (taban çizgisi medyan 386 ms).

**Parser'lar** (M5-T1, `Lyrics/Parsers/`): LRC, Enhanced LRC, TTML, LRCLIB `lyricsfile` (yalnız `backend_schema.md` §7.1'deki sabit şema için küçük YAML alt kümesi; bağımlılık yok, başarısızsa `syncedLyrics`'e düşülür), düz metin. Her biri bağımsız birim testli; bozuk girdide `throw`, zincir bir sonrakine geçer.
- **Çıktı:** `ParsedLyrics`.
  - Satır ve kelime zamanları kaynak ne verdiyse o kadardır.
  - Eksik bitişleri ve kelime zamanlarını `WordTimingEstimator` (M5-T6) tamamlar.
  - Boş metinli LRC satırı sessiz aralıktır.
  - Biçim içerikten algılanır (`LyricsParser.detect`).
- **LRC:**
  - Bir satırda birden çok zaman etiketi metni yineler.
  - `[offset:+ms]` sözleri erkene alır (zaman = etiket − offset, en az 0).
  - Etiketsiz ve bozuk etiketli satırlar atlanır.
- **Enhanced LRC:**
  - `<mm:ss.xx>` etiketinden sonraki parça o zamanda başlar.
  - Bir etikette birden çok kelime varsa süre harf sayısıyla bölünür.
  - Sondaki boş etiket son kelimenin bitişidir.
- **TTML:**
  - Zamanlar mutlak kabul edilir; üst öğenin `begin`'i eklenmez. Standart göreli ister, ama söz dosyalarında `div` ve `p` aynı mutlak eksendedir.
  - Boşluksuz bitişik span'lar (heceler) tek kelimede birleşir.
  - `ttm:role="x-…"` span'ları (arka vokal, çeviri, okunuş) alınmaz.
  - `p` zamanı yoksa kelimelerden çıkarılır.
- **lyricsfile:**
  - Kelime metnindeki sondaki boşluk atılır.
  - Kelime bitişi bir sonraki kelimenin başlangıcı, son kelimede satır sonudur.
  - `plain: |` blok skaleri yok sayılır.
  - Yapı LRCLIB'den alınan gerçek bir kayıtla doğrulandı (2026-12-01); fixture'larda gerçek söz yok, metinler bu proje için yazıldı.

### 4.3 Palette
- Kapak: Spotify URL → indir (önbellek, 300×300 küçült). Music → raw data. Yedek: iTunes Search API `entity=song`.
- Çıkarım (`Palette/PaletteExtractor.swift`): 64×64'e küçült (saydam pikseller atlanır) → OKLab'da k-means (k=5, 8 iterasyon; deterministik başlangıç: ilk merkez ortalama, sonrakiler en uzak piksel, rastgelelik yok) → %2'den küçük kümeler elenir → küme ağırlığı × (kroma + 0,01) ile puanla. Release derlemede ~4 ms/kapak (M1 Pro).
  - `primary`: en yüksek puan (monokromda en ağır küme)
  - `highlight`: primary'den ΔE ≥ 25 (CIE76, CIELAB ölçeği) olan en canlı; yoksa primary tonunda açıklığı kaydırılmış türev
  - `secondary`: en düşük kromalı kayda değer küme
  - Monokrom: ağırlıklı ortalama kroma < 0,035
- Çıkarılan 3 rolün sahnedeki 5 renk rolüne eşlenmesi: `backend_schema.md` §5.1 (`PaletteMapper`).
- Kontrast koruyucu (`ContrastGuard`): `lyric` ve `highlight` ≥ 4.5:1, `secondary` ≥ 3:1; sağlanmazsa ton korunarak OKLab L yükseltilir. Referans zemin **bağıl parlaklığı ≤ 0,05** olan koyu zemindir: sahne zemini (Sahne Modu'nda karartılmış kapak) ve masaüstü scrim'i metnin arkasında bu sınırı korumakla yükümlüdür (M4/M6). Işık rolleri kontrast koruyucuya girmez; bunun yerine alt açıklık sınırı (OKLab L ≥ 0,55, ton korunur) uygulanır (`backend_schema.md` §5.1).
- `PaletteService` (aktör, `palette` sağlığı): önce `palette_cache` (anahtar: ham veri için `sha1:<hex>`, URL için URL), yoksa kapak (veri ya da yalnız HTTPS URL, ≤ 10 MB, 8 sn zaman aşımı) çözülür, çıkarılır, önbelleğe yazılır ve `PaletteReady` yayınlanır. Kapak yok/bozuksa yayın yapılmaz (son palet kalır), sağlık `degraded`. Art arda isteklerde yalnız sonuncusu yayınlanır. Palette modülü NowPlaying'i bilmez; `TrackChanged`/`ArtworkChanged` → `PaletteService.update` bağlantısı uygulama katmanındadır.
- Renk geçişi: parça değişiminde 800 ms OKLab interpolasyon.

### 4.4 Analysis (ses)
- `AudioTap` (ölçümler: `docs/spikes/S1.md`): `CATapDescription(stereoGlobalTapButExcludeProcesses: [])` + özel aggregate device (tap + varsayılan çıkış ana alt aygıt) + `AudioDeviceCreateIOProcIDWithBlock` (kuyruk `nil`). Format 48 kHz stereo float interleaved, 512 kare/geri çağırma; stereo → mono. Açma ~30 ms. Yalnızca bir sunum hedefi görünürken ve müzik çalarken açık; aksi halde tap yok edilir.
- Uygulamadaki yapı (M3-T1): `AudioTapSession` (yakalama kaynağı, `AudioCaptureSource` protokolü) → `AudioRingBuffer` (tek yazıcılı/tek okuyuculu, kilitsiz; indeksler CAtomics; geri çağırma başına (kare indeksi, host zamanı) damgası; taşma ve zaman sıçraması `discontinuity` olarak bildirilir) → `AudioAnalysisService` (ayrı `userInteractive` kuyruk, 10 ms'de bir okur; FFT → EnergyEnvelope → BeatTracker; `AnalysisFrame` yayınlar; `systemAudio` sağlığı).
- **Gerçek zamanlı yol**: IOProc yalnız `AudioRingWriter.write` çağırır; yazıcı ham işaretçi ve atomiklerden oluşan bir yapıdır, `AudioBufferList` doğrudan işaretçi aritmetiğiyle okunur (`UnsafeMutableAudioBufferListPointer` modül dışı metaveri erişimcisi ve `read` eşyordamı çağırıyordu). Doğrulama: `LirevoKit/Scripts/check_realtime_path.py` release nesne dosyalarında bu fonksiyonların hiç dış çağrı (ayırma, ARC, kilit) yapmadığını denetler; olumlu kontrol içerir. Instruments Allocations dışa aktarımı yalnız iz sonunda yaşayan ayırmaları içerdiği için (geçici ayırmalar görünmez) bu ölçüt için kullanılamadı; test içinden malloc bölgesi kancası macOS 27'de süreci çökertti.
- **Yaşam döngüsü ve izin**: Sistem sesi izni için istem açmadan sorgulama yapan public API olmadığından tap, kullanıcı Sistem Durumu'nda (sonra onboarding'de) "İzin ver…" demeden hiç başlatılmaz (`systemAudio.enabled`); öncesinde sağlık `unavailable(audioCaptureNotRequested)`. "İzin ver…" tap'i müzik çalmıyor olsa bile 4 sn açar (istem tıklama anında çıkar). Sonra tap yalnız müzik çalarken açıktır (sunum hedeflerinin görünürlüğü M4'te koşula eklenecek).
- Hiçbir süreç ses çıkarmıyorken tap geri çağırma üretmez (0 örnek); bu "izin yok" sessizliğinden (sıfır değerli örnekler) farklıdır ve hata sayılmaz.
- Varsayılan çıkış aygıtı değişiminde (`kAudioHardwarePropertyDefaultOutputDevice` dinleyicisi) aggregate yeniden kurulur.
- İzin reddi hata kodu üretmez; tap tam sıfır örnek verir. Oynatıcı `playing` iken 3 sn dijital sessizlik → `systemAudio` `degraded(audioSilent)` ("ses alınamıyor, izin kapalı olabilir") ve SyntheticPulse (M3-T5); ses gelince otomatik `ok`. Sistem Durumu satırında "Ayarları Aç" → `x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture` (Ekran ve Sistem Sesi Kaydı; bağlantının doğru bölümü açtığı elle doğrulanmadı).
- `FFTAnalyzer` (`Analysis/FFTAnalyzer.swift`): 2048 örnek, hop 512, Hann pencere (`vDSP_HANN_NORM`, birim güç ölçekli), vDSP. Çıktı: 32 log-ölçekli bant, RMS, spektral akı.
  - Bantlar 30 Hz–16 kHz log aralıklı; alt bantlar bir FFT kutusundan (23,4 Hz) dar olduğu için her banda en az bir kutu düşecek şekilde kaydırılır. Bant değeri = kutu güçleri toplamının dB'si; 0 dB = kutuya denk gelen tam ölçekli sinüs (referans pencere toplamından hesaplanır). Bant sınırına denk gelen sinüs −0,8 dB'ye kadar düşük okunur. 0…1 ölçek: `(dB + 70) / 70`.
  - Akı: `log(1 + 1000·|X|/Σw)` değerindeki pozitif değişimin kutu başına ortalaması (30 Hz–16 kHz); sönme akı üretmez.
  - `SpectrumFramer`: keyfi büyüklükte gelen mono örneklerden dairesel arabellekle her 512 örnekte bir kare; zaman damgası pencere merkezi. Parça boyutu sonucu değiştirmez. Release derlemede 10 sn ses ≈ 12 ms'de analiz edilir (M1 Pro; gerçek zamanın ~800 katı).
- `BeatTracker` (`Analysis/BeatTracker.swift`): Spektral akı tepe noktaları + uyarlanabilir eşik, tempo tahmini (otokorelasyon, 70–180 BPM).
  - Onset: akının yerel tepesi (1 kare ileri bakış, ~11 ms), son 1,5 sn ortalama + 1,5σ üstü.
  - Tempo: son 6 sn onset zarfının otokorelasyonu, 0,5 sn'de bir; L+2L+3L katları 0,5 BPM ızgarada, 120 BPM çevresine log-Gauss ön eğilim (1 oktav). Çift tempo seçilenin ≥ %70'i kadar güçlüyse çift tempo seçilir (vurgulu 4'lükler yarı tempoyu kayırıyordu). Belirginlik < 0,2 ise tempo kabul edilmez (gürültüden sahte tempo çıkmaz).
  - Faz: tempo bilinince vuruş tahminle, gecikmesiz yayınlanır; tolerans (min(100 ms, ¼ periyot)) içinde gelen onset fazı iki yönde de düzeltir; 4 onaysız vuruştan sonra faz bırakılır. Tempo yokken yalnız ortalama + 3σ üstü onset'ler vuruştur.
  - Ölçüm (sentetik metronom, 6 tempo × 3 arka plan, ±70 ms): yakalama %100, isabet %97–100, tempo hatası ≤ 0,5 BPM, ortalama sapma ±7 ms. Gerçek müzikle ölçülmedi; AudioTap (M3-T1) bağlanınca elle doğrulanacak.
- `EnergyEnvelope` (`Analysis/EnergyEnvelope.swift`): kare RMS'inin 2 sn ve 8 sn hareketli ortalaması → "nakarat/yükseliş" algısı (kısa/uzun oranı > 1.3). `isRising` histerezisli: 1,3'ü geçince açılır, 1,15'in altında kapanır. Uzun pencerede 2 sn veri birikmeden veya uzun ortalama ≈ −60 dBFS altındayken oran 1. Kareler arasında 0,5 sn'den uzun boşluk geçmişi sıfırlar (duraklatma sonrası sahte yükseliş olmaz). Halka arabellek, kare başına ayırma yok.
- `SyntheticPulse` (yedek, `Analysis/SyntheticPulse.swift`): kelime başlangıçları + sabit 0.5 Hz nefes dalgası ile nabız üretir; kareler `isSynthetic = true`, RMS 0,08–0,22 aralığında nefes, kelime başlangıcında akı 0,6 + vuruş (güven 0,4) ve 280 ms sönen nabız. `AudioAnalysisService` müzik çalarken gerçek ses yoksa (izin istenmedi, tap kurulamadı, 3 sn tam sessizlik, 3 sn hiç örnek gelmedi) 60 Hz sentetik kare yayınlar; gerçek ses gelince durur, ikisi aynı anda yayınlanmaz (sessizlikte gerçek kareler bastırılır, analiz geri dönüşü görmek için sürer). Kelime başlangıçları `setWordOnsets` ile verilen kaynaktan (host zamanı) okunur; söz zaman çizelgesi M5'te bağlanacak, o zamana kadar yalnız nefes dalgası.
- İzleme (M3-T6): `AnalysisMonitor` (uygulama) yalnız bir görünüm açıkken `AnalysisFrame`'e abone olur ve en fazla 30 Hz yansıtır; Sistem Durumu "Sistem sesi" satırında açıklama ("Analiz ediliyor · 95 BPM" / "Yumuşak nabız (ses yok)" / "Müzik bekleniyor"); yalnız DEBUG'da "Audio Analysis" penceresi (bantlar, RMS, vuruş, tempo, enerji oranı, kare hızı).
- İş parçacığı: Ses geri çağrısı gerçek zamanlı iş parçacığında yalnızca halka arabelleğe yazar; FFT ayrı bir yüksek öncelikli kuyrukta. Gerçek zamanlı iş parçacığında bellek ayırma/kilit yok.

### 4.5 SceneEngine
- `Scene` (preset) = statik parametreler. `SceneState` = her karede hesaplanan dinamik değerler.
- Girdiler: `PlaybackClock`, `LyricsTimeline`, `Palette`, `AnalysisFrame`, `PowerBudget`, `VisibilityState`.
- Çıktı (`SceneFrame`, her kare):
```swift
struct SceneFrame: Sendable {
    var time: TimeInterval
    var colors: ResolvedPalette
    var rim: RimParams         // intensity, thickness, glow, hueShift, pulse
    var lyrics: LyricsFrame    // aktif satır, aktif kelime, kelime ilerlemesi 0..1, sonraki satırlar
    var card: CardParams
}
```
- **Uygulanan biçim (M6-T1, `SceneEngine/SceneEngine.swift`):** `SceneEngine` `@MainActor` bir sınıftır. Girdileri şunlardır: `ingest(AnalysisFrame)`, `palette`, `timeline` (çalan parçanın `LyricsReady`'si), `maxFramesPerSecond` ve `position` kapanışı (`clock.reading().lyricsPosition`). Çıktısı `frame(at:)` → `SceneFrame { time, position, palette, rim: RimDynamics, lyrics: LyricsFrame?, maxFramesPerSecond }`.
  - Aynı zamanla tekrar sorulursa aynı kare döner: konum bir kez okunur, ışık ilerlemez.
  - `RimParams` (kalınlık, glow) `Rendering`'de kalır, sahne modeliyle (M6-T3) taşınır. `VisibilityState` M6-T5'te, `CardParams` M7'de eklenir.
  - Işık (`RimLightScreen`) kareyi motordan okur. Söz katmanı şimdilik saati doğrudan okur (kullanıcı kararı 2026-12-13: yalnız ışık taşındı).
  - Ölçülen: ~1,7 µs/kare (hata ayıklama derlemesi, 400 satır, 94 Hz analiz, iki ekran; bütçe 500 µs).
- **Sahne modeli (M6-T3):** `Scene` (Codable, `.lirevoscene`) ve `SceneStore` (actor: hazırlar + `scenes/` klasörü, etkin sahne `scene.activeId`, `SceneChanged` olayı); doğrulama ve içe/dışa aktarma kuralları `backend_schema.md` §4'te.
  - Uygulama (M7-T2, `SceneApplier`): etkin sahne seçilince alanları canlı ayarlara yazılır. Bu ayarlar `lyrics.enabled|style|preferEmoji`, `rim.enabled|animation|softFlash|flashLimit|thickness|glow|intensity|stops|ratio`, `motion.beatWeight|wordWeight` ve `card.*`'dır.
    - Denetleyiciler bu ayarları saniyede bir okur; menü ve sahne değişiminde hemen okur.
    - Menüdeki hızlı geçişler ve stil seçici aynı ayarları değiştirir. Bunlar sahne değişene kadar geçerli geçici geçersiz kılmalardır.
    - Uygulama yeniden açıldığında, sahne değişmediyse (`scene.appliedId`) geçersiz kılmalar korunur.
    - Henüz uygulanmayan sahne alanları: söz yazı tipi, ağırlık, boyut ve konumu, çeviri, romanizasyon, elle renkler, doygunluk, sallanma (M7-T3).
    - Işık kalınlığı ya da parıltısı değişince şerit pencereleri yeniden kurulur.
  - Ad notu: `Scene` SwiftUI'nin `Scene` protokolüyle, `SceneEngine.Scene` yazımı da modüldeki `SceneEngine` sınıfıyla çakışır; uygulamada `LirevoScene` takma adı kullanılır.
- Söze duyarlı ışık (N-02): `rim.pulse = max(beatPulse × beatWeight, wordOnsetPulse × wordWeight)`; enerji yükselişinde `intensity` +%20.
- Işık animasyonu (M4-T4, `SceneEngine/RimAnimator.swift`): saf `RimAnimator` `AnalysisFrame`'leri alır ve her karede `RimDynamics` üretir: yoğunluk çarpanı, parıltı çarpanı, akış zamanı, sürekli çizim gereksinimi. Ana iş parçacığında paylaşılan `RimMotion` bunu tüm ekranlara dağıtır; aynı zamanla tekrar sorulursa durum ilerlemez.
  - `musicSync`: vuruşta nabız (40 ms doğrusal yükseliş, 280 ms `(1−u)²` sönüm). Genlik `beatWeight × min(1, 2 × beatConfidence)`: gerçek müzikte güven çoğu zaman 0,1–0,4 (M3) olduğu için güven ikiyle çarpılır, 0,5 ve üstü tam genlik.
    - Nabız yoğunluğu `1 + 0,5·p`, parıltıyı (düşüş uzunluğu) `1 + 0,3·p` katına çıkarır. Parıltı çarpanı en çok `RimDynamics.maxGlowScale` = 1,3; şerit kalınlığı (`RimParams.peakReach`) buna göre ayrılır, böylece ışık kesilmez.
    - Vuruştan sonra akış hızı en çok 1,6 katına çıkar (τ 350 ms). Akış zamanı birikimlidir; hız değişse de renk sıçramaz, geri gitmez.
    - `energyRatio > 1,3` → yoğunluk hedefi ×1,2 (τ 0,5 sn). 1 sn kare gelmezse hedef nötre döner.
  - `rim.softFlash`: 90 ms yükseliş, 450 ms sönüm, ×0,6.
  - `idle` ("Sabit"): akış ve nabız yok, akış konumu korunur. Ekran saati durur; yalnız renk/parametre değişince tek kare çizilir.
  - `breathe` ("Nefes"): müzikten bağımsız 6 sn'lik kosinüs dalgası (yoğunluk 0,65–1); akış sürer.
  - `lyricReactive` (M6-T2): `musicSync` + kelime nabzı; nabız `max(vuruş, kelime)`.
    - Kelime nabzının genliği `wordWeight`'tir (`motion.wordWeight`, varsayılan 0,4). Zarfı 30 ms yükselip 200 ms'de söner; vuruştan kısadır, çünkü kelimeler sıktır.
    - Kelime başlangıcını `SceneEngine` söz durumundan bulur: (satır, kelime) değişince başlangıç anı host zamanına çevrilir.
    - Kelime 0,25 sn'den eskiyse (atlama, geri sarma) nabız atılmaz.
    - Flaş sınırlayıcı kelime nabızlarına da uygulanır.
  - Hareketi Azalt açıkken mod `idle` olur (`ui_ux_brief.md` §8).
  - Sahne ayarları (M7) gelene kadar mod `rim.animation`, `rim.softFlash` ve `motion.beatWeight` tercihlerinden okunur; ayar yoksa `musicSync`, yumuşak flaş **açık** (`ui_ux_brief.md` §6.3; M4-T4'te yanlışlıkla kapalıydı, M4-T5'te düzeltildi), 0,7. Işık görünürken tercihler saniyede bir yeniden okunur (geçici; M7'de ayar değişim olayıyla değişecek).
- Flaş sınırlayıcı (M4-T5, `SceneEngine/FlashLimiter.swift`): herhangi bir 1 sn içinde ışığın göreli parlaklığında en fazla 3 flaş olabilir (WCAG 2.3.1).
  - **Parlaklık:** `yoğunluk çarpanı × parıltı çarpanı`; durağan hâlde 1.
  - **Flaş:** WCAG'daki gibi iki zıt büyük değişim (yükseliş + sönüş). Sınır, pencere başına 6 büyük değişim olarak uygulanır. Kullanıcı kararı (2026-11-30): ilk sürümdeki "3 değişim/sn" kuralı WCAG'dan iki kat sıkıydı ve ≳ 60 BPM'deki tam nabızları kısıyordu.
  - **Büyük değişim:** son dönüm noktasından %20'den fazla sapma. Dönüm noktası aynı yöndeki hareketle uç değere kayar.
  - **Doygun kırmızı:** ışık renklerinden biri doygun kırmızıysa (doğrusal sRGB'de R/(R+G+B) ≥ 0,8) eşik %10 olur.
  - **Sınıra gelince:**
    - ters yöndeki hareket eşiğin hemen altında tutulur;
    - sinyal düşük geçiren filtreden geçer (τ 250 ms);
    - aynı yöndeki ilerleme serbesttir.
  - **Uygulama:** sınırlanan parlaklık iki çarpana eşit oranda (karekök) dağıtılır, parıltı `1…1,3` içinde kalır. Akış zamanına dokunulmaz. Sabit modda sınırlayıcı devrede değildir.
  - **Sonuç:** vuruş izleyicinin 70–180 BPM aralığında (≤ 3 vuruş/sn) her nabız bir flaş olduğundan, nabızlar normalde sınırlanmaz. Sınırlayıcı, sıkışık sahte vuruşlarda ve hızlı enerji dalgalanmalarında devreye girer.
  - **Kapatma:** varsayılan açık; `rim.flashLimit = false` ile kapatılır. Ayar arayüzünde (M7) onay ister. Hareketi Azalt her durumda `idle` yapar.
- `FrameClock` (M4-T7; ayrı bir tip değil, `RimLightScreen`'in ekran saati): `NSView.displayLink(target:selector:)` (macOS 14+), ekran başına. `preferredFrameRateRange` en yüksek değeri güç bütçesinden (`maxFramesPerSecond`); sürekli olmayan modda ve ekran uyurken saat durur. Hedef fps PowerGovernor'dan (`preferredFrameRateRange`). Metal görünümleri bu saatle elle sürülür; `MTKView`'ın kendi zamanlayıcısı kullanılmaz: ProMotion'da 60 fps isteğinde 16,7/25 ms düzensiz aralık verdi (`docs/spikes/S6.md`).

### 4.6 Rendering

**RimLightRenderer (Metal)**
- Ekran başına dört şerit pencere, her birinde bir `CAMetalLayer` (`bgra8Unorm`, saydam; renk shader'da sRGB'ye kodlanır ve alfa **gama uzayında** önceden çarpılır — doğrusal rengi `_srgb` biçime yazmak sönük parıltıyı geniş ve opak gösteriyordu, M4-T2 bulgusu). Şerit kalınlığı = en geniş nabızda ışığın %1'e söndüğü mesafe (`thickness + ln(100)·(glow·0,6+4)·1,3`, `peakReach`; M4-T4), ekranın kısa kenarının en fazla ¼'ü; varsayılan parametrelerle 1728×1117 ekranda 234 pt, ekranın %58'i (`RimGeometry`). Nabız payından önce (M4-T2) bu değer 183 pt / %36'ydı; pencereler saydam ve tıklanamaz, ama doldurulan piksel arttı (GPU etkisi M4-T7 ölçümünde). Her şerit pikselini ekran koordinatına çevirir, şeritler kesintisiz birleşir. Bir ekranın dört şeridi tek komut arabelleğinde, ekranın `displayLink`'iyle çizilir (`RimLightScreen`; kare hızı/güç M4-T7).
- Ölçüm: 5K (5120×2880) çevrimdışı GPU medyan 0,55 ms (hedef ≤ 1 ms). Dahili ekranda canlı:
  - M4-T2: medyan 0,53 ms, p95 5,7 ms (120 fps).
  - M4-T7 (fiş, 60 fps, nabız payıyla daha geniş şerit): medyan 0,91 ms, p95 0,92–1,24 ms. p95 sıçramaları 120 fps'teki saat ve güç durumu geçişleriyle ilişkiliydi; 60 fps sınırıyla kayboldu.
- Fragment shader (`Rendering/RimLightShader.swift`, çalışma zamanında derlenir): yuvarlatılmış dikdörtgen SDF (dahili ekranda ~10 pt, harici 0), kenardan içeri uzaklık `d`; `d ≤ thickness` tam, sonra `exp(-(d − thickness)/(glow·0,6+4))`, şerit sınırına doğru (bandın son %30'u) yumuşakça 0; yatay ve dikey kenarların ışığı köşede `1 − (1−a)(1−b)` ile birleşir (çapraz çizgi yok); ekran köşesinde 1 piksel kenar yumuşatma; gradient konumu merkeze göre açıdan, saat yönünde `flowPeriod` (12 sn) turla akar, `stops`/`ratio` uygulanır; renkler doğrusal sRGB, `intensity` ile ölçeklenir.
- Notch: ışık notch'u dikkate almaz, ekran kenarı boyunca çizilir; notch bölgesindeki ışık donanım kesitinde görünmez (kullanıcı kararı, 2026-11-30: notch'a özel davranış kaldırıldı). M4-T3'te "sar/atla" modları uygulanıp denendi; "atla" kesinti gibi görünüyordu ve yeni MacBook modellerinde notch kalktığı için özellik gereksiz bulundu (`docs/manual_tests/M4.md`).
- Mod `Sabit` (`idle`) ise ekran saati durur; parametre/renk değişince tek kare çizilir (`RimLightScreen.motionChanged`, `params` değişimi; M4-T4). `presentsWithTransaction` gerekmedi.

**LyricsRenderer (SwiftUI + Metal shader)**
- Ortak görünüm modeli: `LyricsFrame`. Her stil ayrı `View`.
- **Visual** (M5-T9, `Rendering/Lyrics/VisualLyricsView.swift`):
  - Ortalı iki satır: odaktaki satır (geçmiş kelimeler `lyric`, aktif `highlight`, gelecek `secondary`) ve altında sonraki satır (`secondary`, 0,72×).
  - Kelime dolgusu soldan sağa ilerlemeyle; `exact` keskin, `estimated` yumuşak kenarlı (genişliğin %35'i).
  - Uzun satırlar açgözlü satır sayısı korunarak en dar genişliğe dengelenir (`BalancedFlowLayout`).
  - Satır geçişi yay animasyonu (0,45/0,85); Hareketi Azalt'ta yalnız opaklık (240 ms).
  - Scrim: pencereyi dolduran eliptik gradyan, merkezde %35 siyah (bulanıklık yok).
  - Enstrümantal: üç nokta, 1,2 sn döngü.
  - Sürücü `LyricsOverlayView`: `TimelineView(.animation(minimumInterval: 1/fps, paused: !çalıyor))` her karede `PlaybackClock.reading().lyricsPosition` → `LyricsTimeline.frame`.
- **Masaüstü söz katmanı** (`LyricsOverlayController`):
  - `.content` katmanı, yalnız ana ekranda, ortada, ekranın %70'i genişlikte; tıklanamaz, paylaşım dışı.
  - Çalarken ve o parçanın `LyricsReady`'si gelmişken görünür. Parça değişince temizlenir; duraklatınca zaman donar, 30 sn sonra gizlenir.
  - Kare hızı güç bütçesinden; ekran uyurken durur. Konum/stil ayarları M7'de.
- **`LyricsService`** (`Lyrics/LyricsService.swift`):
  - `TrackChanged` → zincir → `LyricsDocumentBuilder` → `LyricsReady` / `LyricsUnavailable(notFound | unsyncedOnly | unreachable)`. Yeni parça önceki aramayı iptal eder.
  - `unsyncedOnly` olayı yavaş kayan belgeyi taşır (`LyricsDocumentBuilder.buildUnsynced`: satırlar parçanın %6–%94'üne metin uzunluğuyla orantılı, kelime zamanı yok). Katman yalnız kullanıcı menüden "Yine de göster" derse onu gösterir; tercih oturumda parça başına hatırlanır.
- **Enstrümantal ara** (M5-T15): `LyricsFrame.isInstrumentalBreak`, satırsız boşluk ≥ 5 sn (giriş dahil, çıkış hariç: parça sonu bilinmiyor). Önceki satır bittikten 0,8 sn sonra başlar, sonraki satırdan 1,2 sn önce biter. Visual noktaları çizer; Metal stillerde Metal görünümü söner ve durur (CPU), yerine SwiftUI noktalar; durum 200 ms'de bir okunur.
- **Menü söz satırı** (M5-T15, `LyricsMenuState`): bulunamadı → "Dosya ekle…" (dosya seçici; `~/Music/Lyrics/Sanatçı - Başlık.uzantı` olarak kopyalanır, `LyricsService.refresh`); ulaşılamıyor; senkronsuz → Yine de göster / Gizle.
  - Sistem Durumu "Söz kaynağı": sağlık (ulaşılamıyorsa `degraded`) + açıklama (kaynak ve kalite).
  - LRCLIB `lrclibProvider` bayrağı açıksa zincire girer.
- `LyricsTimeline` (M5-T8, `Lyrics/LyricsTimeline.swift`): zamandan `LyricsFrame`.
  - Alanlar: aktif satır (başlangıç ≤ t < bitiş), son başlamış kelime ve ilerlemesi (kelimeler arası boşlukta 1'de kalır), satır ilerlemesi, önceki/sonraki satır, sonraki satıra kalan süre.
  - Satır başlangıçlarında ve satır içi kelime başlangıçlarında ikili arama, ayırma yok. Ölçüm: 400 satır × 12 kelimede debug 0,48 µs, release 0,05 µs/sorgu (ölçüt ≤ 20 µs).
  - Örtüşen satırlarda (düet) son başlayan bitmişse geriye 4 satıra kadar hâlâ süren aranır.
  - Boşlukta görünümün ortaya alacağı satır: sonraki satıra ≤ 0,6 sn kaldıysa o, değilse önceki (`focusLineIndex`).
- `Ship` (M5-T11): Fisheye ile aynı Metal yolu (`LyricsMetalRenderer`, `shipLine*` shader'ları).
  - Satırlar eşit boyda bir duvarda dizilir; aynı yay kayması kullanılır.
  - Köşe shader'ı duvarı X ekseninde 18° geriye yatırır (üst uzakta), Y ekseninde ±6° / 20 sn sallar (çalma zamanına bağlı; duraklatınca durur) ve perspektifle yansıtır (kamera görünüm yüksekliğinin 1,6 katı uzakta). SwiftUI `rotation3DEffect` her karede yeniden çizim demekti, kullanılmadı.
  - Geçmiş kelimeler söz rengi %90, gelecekler ikincil %45; derinliğe göre opaklık (merkezden 4,5 satırda sıfır).
  - Aktif kelime soldan sağa vurgu, 1,06 ölçek (parça shader'ında kelime ortasından), yalnız dolmuş kısımda dokunun bulanık mip düzeyinden hafif parıltı.
  - Hareketi Azalt: düz duvar; eğim, sallanma, kayma, ölçek ve parıltı yok.
  - Her iki Metal stilde pencerenin üst/alt kenarına yaklaşan satırlar yükseklik %12'lik bantta söner.
  - Ölçüm (aynı koşullar): CPU %7,7–7,9, GPU medyanı 0,78 ms.
- `Fisheye` (M5-T10, `Rendering/Lyrics/LyricsMetalRenderer.swift`, `LyricsMetalShader.swift`, `LyricsMetalView.swift`, `LyricLineRaster.swift`): saf Metal, kendi `CAMetalLayer`'ı ve ekran saati (`NSView.displayLink`, güç bütçesinin hızında; çalmıyorken durur).
  - Satırlar bir kez CoreText ile alfa dokusuna çizilir (Visual ile aynı dengeli bölme, kelime konumları kaydedilir), mipmap'li; görünür ~7 satır önbellekte. Lens merkezde ~1,54× büyüttüğü için dokular ekran ölçeğinin 1,5 katında.
  - Kare başına satır başına bir dörtgen: parça shader'ı çıktı noktasını lensle kaynağa çevirip satır dokusunu örnekler (tam ekran ara doku yok). Renk durumu shader'da: geçmiş söz rengi %90, gelecek ikincil, aktif satırda geçmiş kelimeler söz rengi, aktif kelime soldan sağa vurgu (`exact` keskin, `estimated` kelime genişliğinin %35'i yumuşak kenar).
  - Kayma: odak satırına geçişler yay eğrisinden (0,45 / 0,85) her karede hesaplanır ve süren geçişler toplanır (hızlı satırlarda sıçrama yok). Ölçek merkezde 1, uzakta 0,58; opaklık 3,5 satırda sıfır.
  - Eliptik lens, güç 0,35: dikey yarıçap yüksekliğin %40'ı, yatay yarıçap satır genişliğinin %60'ı (dairesel lens sütundan dar kalınca kelimeleri yamultuyordu).
  - Enstrümantal parça ve Metal yoksa Visual stile düşer. Hareketi Azalt: lens ve kayma kapalı.
  - Ölçüm (M1 Pro, 1728×1117 pt @2x, 60 fps, Release): süreç CPU'su %10,6–11,5, GPU medyanı 0,63 ms/kare. SwiftUI `distortionEffect` sürümü %50'ydi (kayan ölçekte harf bitmap'leri her karede yeniden üretiliyordu), basamaklı ölçekle %25 — lensin altında her karede bir şey değişince taban maliyeti ~%20 (`docs/manual_tests/M5.md`).
- **Kelime simgeleri** (M5-T12'de `Fisheye Visual` stili olarak; kullanıcı kararı 2026-12-13 ile stil kaldırıldı): Fisheye ve Ship'te satır sonunda, Visual'da kelimenin yanında `SymbolMapper` simgeleri. Açık/kapalı sahnedeki `icons.enabled` (`lyrics.icons`). Eski `fisheyeVisual` değeri Fisheye olarak okunur (`Rendering/Lyrics/LyricsIcons.swift`).
  - Satır başına en çok 2 farklı kavram, kelime sırasıyla. Satır dokusunda simgeler için yuva ayrılır (dengeli bölmeye kelime gibi katılır; satırla birlikte ortalanır).
  - Simgeler ayrı geçişte çizilir: Fisheye'da aynı lensle, Ship'te aynı duvar izdüşümüyle (`shipIconVertex`). SF Symbol beyaz şablon olarak rasterleştirilip shader'da renklenir (aktif satırda vurgu, geçmişte söz rengi); emoji kendi renkleriyle. Dokular önbellekte.
  - Aktif satırda simge, kelimesi söylenince yayla 1,2×'e "pop" eder (response 0,22, damping 0,55; ~220 ms'de tepe). Geçmiş satırda 1× ve %40 opak; gelecekte ve henüz söylenmemiş kelimede gizli.
  - Eşleme sözler gelince `LyricsOverlayController`'da asenkron; parça değiştiyse sonuç atılır. `lyrics.preferEmoji` açıksa SF Symbol yerine emoji.
  - Ölçüm (M5-T12, simgeli Fisheye): CPU %6,8, GPU 0,9–1,8 ms.
- `Visual`: Düz satırlar, eşleşen kelimenin yanında SF Symbol/emoji "pop" (yay animasyonu, 220 ms).
- `Odak` (M7S-T1, `Rendering/Lyrics/FocusStack.swift`; ayrıntı `ui_ux_brief.md` §7.2): Fisheye ile aynı Metal yolu, kelime başına bir dörtgen (`word*` shader'ları).
  - `FocusStack` saf yerleşim: odaktaki satır = başlamış son satır; kelime derinliği sonraki kelimelerin başlangıçlarından yay (0,22 / 0,86) toplamı. Aynı zaman aynı görüntü.
  - Doku: satır söz boyunun 1,6 katında, her kelime kendi sırasında ve çevresinde boşlukla (`LyricLineRaster.makeIsolated`): mip bulanıklığı ve parıltı komşuya taşmaz, kutu kenarında iz kalmaz. Ekran ölçeğinin 1,25 katı (vuruş payı).
  - Mip düzeyi shader'da açıkça hesaplanır (küçülme + alan derinliği). Örtük türev kutu dışını maskeleyen dalda tanımsız kalıp kenarda yanlış düzey seçiyordu.
  - Hareket bulanıklığı tek geçişte 7 örnek (yönlü + radyal), ara doku yok. GPU medyanı < 2 ms (Sahne boyutu, `FocusSnapshotTests.gpuTimeAtStageSize`).
  - Kelimesiz satır (senkronsuz söz): Fisheye yolu.
- `Kolaj` (M7S-T2, `Rendering/Lyrics/WordStackRenderer.swift`): Odak ile aynı yığın ve kelime yolu (`FocusStack.Config.collage`: 3 kelime, bulanıklık yok, kâğıt anında belirir); ortak çizim `encodeWordStack`.
  - Odak kelimesinin altında kâğıt şerit ve gölgesi (`paper*` shader'ı, kelime başına iki dörtgen): kenar eğimleri ve tırtıklar kelimeden türetilen tohumla, yüzeyde hafif doku.
  - Kelime dörtgeni dönme ve eğiklikle çizilir (`wordVertex`), şerit aynı dönüşümle. Açı/eğiklik/kayma kelimeden türetilir.
  - Şerit rengi vurgunun krem kâğıda doğru pastel hâli; göreli parlaklık en az 0,4, üstündeki yazı kontrastı yüksek olan (koyu mürekkep ya da söz rengi).
- `Takımyıldız` (M7S-T3, `Rendering/Lyrics/Constellation.swift`): aynı boşluklu kelime dokuları. `ConstellationLayout.clusters` satırları kümelere ayırır (en çok 18 düğüm, alan küçükse `capacity`; satır bölünmez; 5 sn'lik arada yeni küme), `layout` kümenin yıldızlarını yerleştirir (önbellekte; görünüm boyutu değişince yenilenir), `ConstellationState` kare durumunu verir (saf).
  - Yerleşim: her yıldız öncekinden 24 rastgele aday (yön, alanla orantılı uzaklık); aktif boydaki yazısı önceki etiketlere değmeyen adaylardan önceki yıldızlara en uzak olanı, bir eşiğe kadar (ağ yayılır ama kenara dizilmez).
  - İlk sürüm (soldan sağa iki seviyeli dalga) okunur ama istenen yıldız haritası değildi (kullanıcı kararı 2026-12-19).
  - Ek bağlantılar yerleşimle birlikte üretilir (`Result.links`): ardışık olmayan en yakın yıldız, yıldız başına en çok 3 çizgi; ana zincirle aynı anda uzar, daha soluk.
  - Çizgi, yıldız ve işaretçi `shape*` shader'ı (kapsül uzaklığı; işaretçi çember + sivrilen ışınlı dört köşeli yıldız + çekirdek + hale; düğümlerde aynı yıldızın çembersiz kısa hâli). Hale dörtgenin kenarına varmadan sıfıra iner: önce kenarda soluk bir kare görünüyordu (kullanıcı bildirimi 2026-12-19). Çizgiler yıldızdan yıldıza, etiketlerin üstünden geçebilir. Etiket yıldızın sağ altında; aktif kelime işaretçinin dışına çekilir (`textOffset`).
- `estimated` kalitede kelime geçişi yumuşak dolma; `exact` kalitede keskin yanma.
- Hareketi Azalt açıksa: 3D ve lens kapalı, yalnız renk geçişi.

**GlassCard**
- macOS 26+: SwiftUI `glassEffect`. 14–15: `NSVisualEffectView` (`.hudWindow`, `.behindWindow`).
- İçerik: kapak, başlık, sanatçı, ilerleme, önceki/oynat/sonraki (AppleScript komutları).
- Uygulama (M7-T1):
  - `Rendering/Card/GlassCardView.swift` görünümdür; ilerleme saniyede iki kez okunur.
  - Uygulamadaki `CardController`, masaüstünde ayrı tıklanabilir bir panel kurar (`.statusBar`, anahtar olmaz, paylaşım dışı). Panel alt kenardan 48 pt yukarıda durur; yatay konumu `card.position`'a göre belirlenir.
  - Görünürlüğü `VisibilityOutput.card` belirler (`card.show`: `never | lockedAndStage | always`, varsayılan `lockedAndStage`). Ayarlar M7-T3'e kadar `card.*` tercihlerinden okunur.
  - Sahne Modu'nda kart sahnenin içinde, alt ortada durur. Kontroller orada salt bilgidir: sahne fare hareketiyle kapandığı için tıklanamaz.

### 4.7 Presentation

**OverlayWindowManager**
- Ekran başına `NSPanel`'ler: `rim` ve `content` (sözler + kart). **Tam ekran pencere kullanılmaz**: ışık kenar başına ince şerit pencerelerle (kalınlık + parıltı), sözler/kart kendi alanı boyutunda pencereyle çizilir; pencere sunucusu her karede tam ekranlık saydam pencere birleştirmez. (M4-T1'de Lightshot'taki siyah ekran sorunu sanılmıştı; Lirevo kapalıyken de oluyor, ilgisiz.)
- Ortak ayarlar: `styleMask = [.borderless, .nonactivatingPanel]`, `isOpaque = false`, `backgroundColor = .clear`, `hasShadow = false`, `ignoresMouseEvents = true` (kart etkileşimli olduğunda kart bölgesi için ayrı küçük panel), `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]`, `sharingType = .none` (ekran paylaşımı dışı bırakma girişimi; tüm yakalama yöntemlerinde garanti değildir).
- Ekran değişimi (M4-T6): `NSApplication.didChangeScreenParametersNotification` → pencereleri yeniden kur.
  - **Ekran tanımı:** ekran `ScreenDescriptor` (Core) ile tanımlanır: kimlik, çerçeve, ölçek, dahili mi. Yeniden kurulum yalnız bu tanım değişen ekranlara dokunur. Bildirim art arda gelse bile değişmeyen ekranlar için iş yapılmaz.
  - **Tak / çıkar:** takılan ekrana pencereler eklenir. Çıkarılan ekranın pencereleri kapanır ve ışığı bırakılır (`onScreenRemoved`).
  - **Çözünürlük, ölçek veya yerleşim değişimi:** önce yeni şerit pencereleri açılıp öne alınır, sonra eskiler kapanır; arada boş kare olmaz. Işık yeni geometriyle kurulur.
  - **Sürekli animasyon:** tüm ekranlar aynı `RimMotion`'ı kullandığı için akış ve nabız ekran değişiminde kaldığı yerden sürer.
  - **Hiç gösterilmemiş katman:** bildirimde kurulmaz; ilk gösterimde güncel ekranlarla kurulur.
- Uygulama (`Presentation/OverlayWindowManager.swift`, M4-T1): katman başına yönetici; ekran kimliği (`CGDirectDisplayID`) başına bir `OverlayPanel` (`canBecomeKey/Main = false`, `isMovable = false`, `hidesOnDeactivate = false`, animasyonsuz). Yeniden kurulumda yeni ekranlara pencere eklenir, kaybolanlarınki kapanır, var olanların çerçevesi güncellenir. Pencereler ilk görünür olduğunda kurulur. `tearDown()` ile kapatılır (`isolated deinit` macOS 15.4+ ister). Geçici görünürlük (`OverlayController`): müzik çalarken görünür, duraklatma/durmadan 30 sn sonra gizlenir; tam `VisibilityPolicy` sonra.

**PresentationHost protokolü**
```swift
protocol PresentationHost: AnyObject {
    var kind: HostKind { get }          // .desktop, .stage, .lockScreen
    func isSupported() async -> Bool
    func activate(screens: [NSScreen]) async throws
    func deactivate() async
}
```
- `DesktopHost`: yukarıdaki paneller, seviye `.statusBar` (sözler), `.screenSaver - 1` (ışık).
- `StageHost` (M6-T7, uygulamada `StageController`):
  - Seviye `.screenSaver − 2`: ışık (`.screenSaver − 1`) sahnenin üstünde kalsın diye; belgede önceden `.screenSaver` yazıyordu.
  - Masaüstü söz katmanı Sahne Modu'nda gizlenir; sözleri sahne aynı modelle, ekran yüksekliğinin %7'si puntoyla çizer.
  - Fare sınırı açılıştaki konuma göredir; 8 pt trackpad'de çok hassastı (elle test), 48 pt. Tuşlar için Erişilebilirlik izni istenmez: uygulama öne alınır, tuşlar yerel izleyiciden okunur; fare olayları ayrıca genel izleyiciden gelir.
  - Boşta tetikleme `stage.idleMinutes` (1–30 dk): çalarken `CGEventSource.secondsSinceLastEventType` ile 10 sn'de bir denetlenir.
  - Kısayol ⌃⌥⌘S, menüde "Sahne Modu" düğmesi (hızlı geçişler M7-T2). Panik gizle Sahne Modu'nu kapatır. Kart M7'de.
- `StageHost` (özgün tanım): Tam ekran opak pencere, seviye `.screenSaver`; herhangi bir tuş veya 8 pt üzeri fare hareketi ile kapanır. Stage bir kilit değildir. Mac'i programla kilitlemenin bilinen yolları private API olduğu için kullanılmaz; bunun yerine Stage ilk açıldığında kullanıcıya bilgi kartı gösterilir ("Uzaklaşacaksan ⌃⌘Q ile kilitle; Deneysel kilit ekranı katmanı açıksa sahne kilit ekranında da devam eder"). Bkz. Açık konu T-3.
- `LockScreenHost` (ayrı target `LockScreenBridge`): Private SkyLight alanı yaklaşımı. Kurallar:
  1. Varsayılan kapalı, ayarlarda "Deneysel" etiketiyle.
  2. `isSupported()`: macOS build numarası yerel allowlist'te **ve** `capabilities.json` bunu kapatmamış **ve** sembol çözümleme (`dlsym`) başarılı.
  3. Tüm private çağrılar tek dosyada, `dlsym` ile dinamik; sembol yoksa `unsupported` döner, çökme yok.
  4. Öz-test: etkinleştirmede semboller çözülür ve alan oluşturulur (kimlik ≠ 0); başarısızsa kalıcı olarak (o OS build için) devre dışı + kullanıcıya Sahne Modu önerisi. Alan ataması programla doğrulanamıyor (`SLSCopySpacesForWindows` çalışan durumda da boş döner, `docs/spikes/S5.md`); görünürlük build başına elle doğrulanıp allowlist'e yazılır. Alan mutlak seviyesi 400.
  - Uygulama (M9-T1): `LirevoKit/Sources/LockScreenBridge` hedefi (LirevoKit ürününde, yalnız `Core`'a bağlı). `SkyLightAPI.swift` tek private dosya: SkyLight `dlopen`, yedi sembol `dlsym` (`SLSMainConnectionID`, `SLSSpaceCreate`, `SLSSpaceSetAbsoluteLevel`, `SLSShowSpaces`, `SLSHideSpaces`, `SLSSpaceAddWindowsAndRemoveFromSpaces`, `SLSSpaceDestroy`); biri eksikse hiçbir çağrı yapılmaz. `LockScreenBridge.makeSpace()` alanı seviye 400'de oluşturup gösterir; `LockScreenSpace` pencere ekler, gösterir/gizler, bir kez kaldırır. `ModuleGraphTests.privateAPIOnlyInBridge` başka dosyada `dlsym`/`SLS…`/SkyLight geçmediğini denetler.
  - Uygunluk (M9-T2, `LockScreenBridge/LockScreenEligibility.swift`): `verifiedBuilds` allowlist'i (elle doğrulanan build'ler) → `FeatureFlags[.lockScreenBridge]` (uzak `capabilities.json` `blockedOSBuilds`/`enabled` ile kapatır) → sembol desteği → bu build'in `lockscreen_probe` kaydı `failed` değil. İlk engel döner. Kayıt: `Persistence/LockScreenProbeStore.swift` (oku, üzerine yaz, sil).
  - Host (M9-T4, `Lirevo/Presentation/LockScreenHost.swift`): kilitlenince (katman etkinse ve görünürlük "Yalnız Sahne Modu" değilse) alan açılır, ışık ve söz pencereleri taşınır (kart ve Sahne Modu taşınmaz; sahne kilitte kapanır, kullanıcı kararı 2026-12-19); kilitliyken kurulan pencereler 500 ms'de bir eklenir. Görünürlük kuralında `lockScreenAvailable` = katman etkin → `lockVisible`. Kilit açılınca alan kaldırılır, ışık ve söz pencereleri masaüstünde yeniden kurulur (kaldırılmış alandaki pencerelere güvenilmez). Alan açılamazsa o oturum `lockFallback` ve tek seferlik bildirim işareti (`lockScreen.fallbackNotice`).
  5. Kilit sırasında çökme koruması: bridge aynı süreçte kalır; XPC yardımcı süreç bu API'de yalıtım sağlamıyor (pencereyi taşıyan çağrı sürecin kendi pencere sunucusu bağlantısıyla çalışır), karar notu `docs/decisions/M9-T6-xpc.md`. Çökme koruması: kilit oturumu işareti (`lockScreen.inSession`) açılışta kalmışsa o build kalıcı devre dışı; Ayarlar'da "Yeniden Dene".

**VisibilityPolicy** (durum makinesi, ayrıntı `app_flow.md` §6)
- Uygulama (M6-T5):
  - `Presentation/VisibilityPolicy.swift` saf bir değer tipidir: girdiler → `state` → `output` (ışık, sözler, kart, uyanık tut, ses). Zamanı (duraklatmadan 30 sn sonra `Idle`) sürücü `isIdle` ile verir.
  - Sürücü uygulamadaki `VisibilityCoordinator`'dır. Çalma, kilit ve ekran uykusu olaylarını dinler, `visibility.mode`'u saniyede bir okur (M7'ye kadar), sonucu ışık ve söz denetleyicilerinin `allowed` iznine uygular. Denetleyiciler kendi çalma/duraklatma kurallarını izinle birleştirir.
  - Henüz yanlış (false) sabit kalan girdiler: Sahne Modu (M6-T7), kilit ekranı katmanı (M9). Kart çıktısı M7'de tüketilir.
  - M6-T6 otomatik gizleme (`Platform/ForegroundAppMonitor.swift`, `AutoHideRules`):
    - Görüntülü görüşme uygulaması (Zoom, Teams, FaceTime, Webex) ön plandayken gizler.
    - Sunum uygulaması (Keynote, PowerPoint, Önizleme) yalnız tam ekrandayken gizler; düzenlerken gizlemez.
    - Lirevo dışında herhangi bir uygulama tam ekrandayken gizler.
    - Özel listedeki uygulama ön plandayken gizler.
    - Ayarlar `autoHide.*`; görünürken saniyede bir yeniden okunur.
    - Tam ekrana geçiş etkinleşme olmadan da olduğu için ön plan saniyede bir yoklanır.
  - Panik gizle (⌃⌥⌘H, `Platform/Hotkeys.swift`, Carbon): ekran uykusu dışında her durumu ezer (Sahne Modu ve kilit ekranı dahil), tekrar basılana kadar sürer. Menü panelinde "Gizlendi" satırı ve Göster düğmesi var. Kısayol listesi ve çakışma uyarısı M7-T5'te.
  - Kilitliyken katman yoksa (LockFallback) ışık ve sözler gizlenir; önceden kilitte açık kalıyorlardı.
- Girdiler: kilit durumu, ekran uyku, çalma durumu, kullanıcı modu (kilitliyken/her zaman), ön plan uygulama kuralları, panik gizle, Stage aktif mi.
- Çıktı: her hedef için `visible | hidden`, render bütçesi.

### 4.8 Platform

| Servis | Uygulama |
|---|---|
| `LockStateMonitor` | `DistributedNotificationCenter`: `com.apple.screenIsLocked` / `com.apple.screenIsUnlocked`; başlangıçta `CGSessionCopyCurrentDictionary()` → `CGSSessionScreenIsLocked` |
| Ekran uyku | `NSWorkspace.screensDidSleepNotification` / `screensDidWakeNotification` → `ScreenSleepChanged` (`ScreenSleepMonitor`, M4-T7). Uyurken ışık ekran saatleri durur: 0 çizim. |
| `DisplayAwake` | `IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep)`. İddia yalnızca şu koşulların hepsi doğruyken tutulur: çalıyor, görünür hedef var, kilitli değil, ekran uyanık. Duraklatmadan 30 sn sonra bırakılır; kilitlenince, ekran uyuyunca ya da hedef kalmayınca hemen bırakılır. M6-T4: hedef görünürlüğü ışık ve söz denetleyicilerinin `onVisibilityChange` çağrısından gelir (`VisibilityPolicy` M6-T5'te). Kilitli ve uyuyan durumlar app_flow §6 tablosunun (LockFallback, Sleeping) sonucudur. |
| `PowerGovernor` | `ProcessInfo.isLowPowerModeEnabled`, `thermalState`, güç kaynağı (IOKit `IOPSCopyPowerSourcesInfo`; bildirim `IOPSNotificationCreateRunLoopSource`). Bütçe (`PowerBudget`, öncelik termal > Düşük Güç > pil > fiş): fiş 60 fps, pil 30 fps, Düşük Güç 24 fps + nabız parıltıyı genişletmez, termal `.serious`/`.critical` → ışık sabit moda ve Sistem Durumu "Kısıtlı". M4-T7: fişte 120 yerine 60 seçildi. Işık yavaş bir animasyon, ProMotion'da 120 fps'in görünür faydası yok. M4-T2'deki p95 5,7 ms sıçramaları 120 fps'te ölçülmüştü; 60 fps'te p95 0,9–1,2 ms. |
| `ForegroundAppMonitor` | `NSWorkspace.didActivateApplicationNotification`; kural listesi (Zoom, Teams, Meet tarayıcı sekmesi ayırt edilemez → tarayıcı için kural yok; Keynote sunum, FaceTime). Tam ekran tespiti: ön plan uygulamasının penceresi ekranı kaplıyor mu (`CGWindowListCopyWindowInfo` sınırları; pencere adı okunmaz, ekran kaydı izni gerekmez) |
| `Hotkeys` | Carbon `RegisterEventHotKey`; çakışmada kullanıcıya uyarı. M7-T5 uygulaması: olay işleyicisi süreç başına tek (ikinci `InstallEventHandler` başarısız oluyordu), kimlikler süreç genelinde. `ShortcutManager` (uygulama): 7 eylem, `shortcuts` (JSON) ayarı. Çakışma = kaydedilemeyen kısayol (başka uygulama tutuyor) ya da iki eylemde aynı kısayol. Sistemin kendi kısayolları (Spotlight vb.) önceden tespit edilmez. |
| Odak | `INFocusStatusCenter` yetkisi istenirse "Odak açıkken sessiz sahne" |

### 4.9 Language
- `SymbolMapper` (M5-T13, `Language/SymbolMapper.swift`, `SymbolSeed.swift`, `WordNormalizer.swift`; Sistem Durumu "Kelime simgeleri"):
  1. El ile seçilmiş tohum sözlük (`Language/Resources/symbol-seed.json`: 128 kavram, 718 kelime, TR+EN) → SF Symbol adı ve emoji. Kullanıcı eklemeleri `symbols/seed.json` (aynı biçim, paketle geleni geçersiz kılar). Ek alınca başka kelimeye dönüşen ya da dolgu gibi çok sık geçen kısa kelimeler bilerek yok (tr: kar→kara, sır→sıra, iş→işte, bak, yer, tek; en: baby, hey, here, way, say, see, look, think).
  2. Kelime adayları: dile göre küçük harf + noktalama/kesme işareti sonrası atılır. İngilizce NLTagger lemma + basit ek soyma; Türkçe küçük kök bulucu (en çok 3 ek, yalnız sözlükte tam eşleşen kök; ünsüz yumuşaması ve kaynaştırma y'si geri alınır; 1–2 harfli köklerde yalnız iyelik/hâl eki).
  3. Genişletme (`symbolMapperML`): `NLEmbedding.wordEmbedding` ile en yakın tohum kelimenin kosinüs benzerliği > **0,66** ise eşle (0,62'den yükseltildi: 0,62–0,64 aralığı hell→wait, crazy→talk gibi anlamsız eşleşmelerle doluydu). `distance(.cosine)` normalize vektörler arası Öklid mesafesidir; benzerlik = 1 − d²/2. macOS'ta Türkçe gömme yok, genişletme fiilen İngilizce; ≥ 4 harf ve işlev kelimesi değil.
  4. SF Symbol `NSImage(systemSymbolName:)` ile doğrulanır; yoksa yalnız emoji (sözlükteki adların ≥ %95'i bu sistemde var).
  5. Yalnız gömme sonuçları (eşleşmeme dahil) `symbol_cache`'e yazılır; tohum her seferinde bellekte aranır.
  6. Yalnız "en" ve "tr"; belge dil bildirmiyorsa metinden tanınır.
  - Kapsam (LirevoBench `symbols`, 189 parça, 2026-12-11): en satırların %46,8'i / kelimelerin %9,6'sı, tr %45,2 / %13,0; diğer diller ~0.
  - Not: Rakip ürünün eşleme tablosu kopyalanmaz.
- `Translator`: Translation framework, satır bazlı toplu çeviri, sonuç önbellekte. Dil paketi yoksa sistem indirme istemi.
- `Romanizer`: Japonca için `CFStringTokenizer` (`kCFStringTokenizerAttributeLatinTranscription`), Korece/Kiril/Yunanca için `applyingTransform(.toLatin)`.

### 4.10 Klip dışa aktarma (v1.5)
- Ekran kaydı **yapılmaz**. Bunun yerine çalma sırasında hafif bir "sahne kaydı" halka arabelleği tutulur: son 30 sn'nin `AnalysisFrame` özeti (30 Hz), pozisyon, palet. İsteğe bağlı: tap'ten gelen PCM (30 sn ≈ 5.6 MB, yalnız bellekte).
- Dışa aktarmada sahne 1080×1920 boyutunda offscreen yeniden render edilir (SwiftUI `ImageRenderer` + Metal doku → `CVPixelBuffer` → `AVAssetWriter` H.264/HEVC).
- Deterministik: aynı girdiler aynı videoyu üretir. Gerçek zamanlıdan hızlı çalışır.

### 4.11 Services
- `CapabilitiesService` (M8-T3): Günde bir `capabilities.json`; ETag ile; imza doğrulama (Ed25519, Sparkle anahtarından ayrı).
  - Son geçerli kopya `Application Support/<ad>/capabilities/`; her okunuşta yeniden doğrulanır ve kurulurken eşzamanlı uygulanır. Başarısız denemeden sonra saatte bir.
  - Bayraklar `LiveFlags` ile çalışırken değişir: LRCLIB (`GatedLyricsProvider`; kapalıyken "yok" değil hata döner, negatif önbellek oluşmaz), kelime simgesi genişletmesi, kilit ekranı katmanı.
  - Sağlık: ayarlanmamış → kapalı; reddedilen dosya → kısıtlı; ağ yok → tamam (son kopya sürer).
- `UpdateService`: Sparkle `SPUStandardUpdaterController`.

## 5. Eşzamanlılık modeli
- `@MainActor`: UI, pencere yönetimi, SceneEngine'in kare çıktısını tüketen renderer'lar.
- `actor`: `NowPlayingService`, `LyricsService`, `PaletteService`, `AppDatabase` (GRDB'nin `Database` tipiyle çakışmasın diye bu ad).
- Gerçek zamanlı ses: C-uyumlu, kilitsiz halka arabellek. İndeksler `CAtomics` C hedefindeki `stdatomic` sarmalayıcılarıyla tutulur (`swift-atomics` üçüncü taraf bağımlılık; `Synchronization.Atomic` macOS 15+ gerektirir, alt sınır 14.2).
- Kare hesaplama: `SceneEngine` kare başına saf fonksiyon, `MainActor` üzerinde ≤ 0.5 ms bütçe.

## 6. Performans bütçeleri

| Bileşen | Bütçe (M1, 60 fps) |
|---|---|
| Ses tap + FFT | ≤ %1 CPU |
| SceneEngine | ≤ 0.5 ms/kare |
| Işık render | GPU ≤ 1 ms/kare/ekran |
| Söz render | GPU ≤ 2 ms/kare |
| Toplam CPU | Çalarken, ışık + sözler, M1 Pro: "Verimli" (30 fps, varsayılan) ~%10–20 stile göre, "Akıcı" (60 fps) ~%23; boşta ~%0. Eski hedef ≤ %5, canlı GPU katmanlarıyla gerçekçi değildi (M8-T1 ölçümü, kullanıcı kararı 2026-12-19; `docs/manual_tests/M8.md`) |
| Ağ | Parça başına ≤ 2 istek (söz + kapak), önbellek isabetinde 0 |

Ölçüm: Instruments (Time Profiler, Metal System Trace, Energy Log) + uygulama içi `os_signpost` aralıkları (`Core/Signposts.swift`: "rim frame", "lyrics frame", "player poll") + `Tools/Perf/measure_cpu.sh` (çalışan uygulamanın ortalama CPU'su ve isteğe bağlı `sample` profili).

M8-T1 bulguları ve kararlar:
- CPU'nun çoğu çizim kodunda değil, kare başına GPU gönderimi ve sistemin kare zamanlamasında (ışık ekran başına 4 katman + söz katmanı). Maliyet kare hızıyla orantılı.
- Fişte kare hızı kullanıcı seçimi (`performance.smooth`, Ayarlar > Gelişmiş > Performans): Verimli 30 fps (varsayılan) / Akıcı 60 fps. Pilde her zaman 30, Düşük Güç ve ısınmada 24 (`PowerBudget.budget`).
- Boş kare atlama: Metal söz stillerinde görüntü imzası (`LyricsMetalRenderer.frameSignature`; yaylar binde bir hassasiyetle) önceki kareyle aynıysa çizilmez. Visual stilde `VisualLyricsView.RenderKey` + `.equatable()`. Ship sallanması sürekli olduğundan her kare çizilir (Hareketi Azalt hariç).
- Visual Metal'e taşındı (kullanıcı kararı 2026-12-19: görünüm aynıysa tüm stiller Metal): `Rendering/Lyrics/VisualMetal.swift`. Aynı düzen (odak satırı dengeli sıralar + satır içi simge yuvaları `LyricLineRaster.make(inlineIcons:)`, %72 sonraki satır, 0,35 × punto aralık), aynı geçiş (eski grup 0,12 sn yukarı sönerek, yeni grup yayla 0,4/0,9 alttan). SwiftUI metni koyu zeminde biraz daha dolgun çizdiği için kaplama eğrisi 0,8 (`LineUniforms.coverageGamma`). CPU %24 → %16. SwiftUI `VisualLyricsView` yalnız yedek (Metal yok, enstrümantal parça).

## 7. Gözlemlenebilirlik
- `os.Logger`: subsystem = bundle ID (`app.lirevo`, `Bundle.main`'den okunur), alt sistem başına kategori (`Core/Log.swift`, `LogCategory`): `app, eventBus, health, featureFlags, persistence, nowPlaying, lyrics, palette, audio, scene, rendering, presentation, lockScreen, platform, power, language, network, updates, capabilities`.
- Log gizliliği: şarkı adı, sanatçı, söz, dosya yolu `privacy: .private` (dinamik dizgiler için varsayılan); yalnız kimlik içermeyen teşhis değerleri `.public`.
- `HealthState.reason` teşhis metnidir, kullanıcıya olduğu gibi gösterilmez ve kişisel veri içermez; Sistem Durumu kullanıcı metnini `SubsystemID` + durumdan lokalize üretir.
- Sistem Durumu panelinde "Teşhis paketini kopyala": sürüm, OS, sağlık durumları, son 200 log satırı (kişisel veri yok; parça adları maskelenir).
- Analytics yok. Çökme raporu: opt-in, Sparkle ile aynı sitede basit uç nokta veya üçüncü taraf (karar: açık).

## 8. Test stratejisi

| Seviye | Kapsam |
|---|---|
| Birim | Parser'lar (LRC/ELRC/TTML), normalizasyon, WordTimingEstimator (S4 korpusuna karşı), PaletteExtractor (sabit görseller), VisibilityPolicy (tüm geçişler), flaş sınırlayıcı |
| Entegrasyon | Sahte `NowPlayingSource` ile uçtan uca SceneFrame üretimi; LRCLIB mock sunucu |
| Snapshot | 4 söz stili × 3 palet × açık/koyu, Hareketi Azalt |
| Performans | 10 dk çalma senaryosu, CPU/GPU eşik testi (CI'da değil, sürüm öncesi) |
| Manuel | İzin reddi akışları, çoklu ekran tak/çıkar, kilit/aç döngüsü 50×, uyku/uyanma |

Test korpusu: 200 parçalık liste (TR/EN/ES/JP/KR) — kaynak isabet oranı ve zamanlama hatası raporu üreten komut satırı aracı (`LirevoBench`).

## 9. Açık teknik konular

| ID | Konu | Not |
|---|---|---|
| T-1 | Kilit ekranı katmanının hangi macOS build'lerinde çalıştığı | 27.2.1 (26B131, `docs/spikes/S5.md`) 27.3 (26C62) ve 27.3.1 (26C91, `docs/manual_tests/M9.md`) doğrulandı; 14/15/26 test edilmedi |
| T-2 | `NSAudioCaptureUsageDescription` ve tap izni akışının macOS 14.2/15/26'daki davranış farkları | 27.2'de ölçüldü (`docs/spikes/S1.md`); 14.2/15/26 açık |
| T-3 | Stage Modu'ndan çıkışta Mac'i public API ile kilitleme yolu | Yoksa ayar önerisiyle yetinilecek |
| T-4 | `sharingType = .none`'ın güncel yakalama API'lerinde etkisi | Otomatik gizleme asıl korumadır |

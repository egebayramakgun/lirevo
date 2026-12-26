# Implementation Plan — Lirevo

> Tek geliştirici (veya geliştirici + AI kod asistanı) varsayımıyla aşamalı plan. Her aşama çalışan, demo edilebilir bir uygulama bırakır.
> Süreler kaba tahmindir (tam zamanlı iş günü).

---

## 0. Çalışma kuralları

- **Her aşama sonunda uygulama çalışır durumda** olmalı. Yarım özellik feature flag arkasında.
- Riskli bilinmeyenler en başta küçük deneylerle (spike) çözülür; spike kodu ana projeye kopyalanmaz, öğrenilen sonuç `docs/spikes/*.md`'ye yazılır.
- Her alt sistem önce **protokol + sahte (mock) uygulama** ile girer; gerçek uygulama sonra. Böylece UI ve SceneEngine erken geliştirilebilir.
- Her PR: birim testleri, `HealthReporting` uygulaması (servisse), Sistem Durumu'nda görünürlük.
- AI asistanla çalışırken görevleri bu dokümandaki görev ID'leriyle ver ("M2-T3'ü uygula, trd.md §4.2'ye uy") ve her seferinde ilgili doküman bölümünü bağlama ekle.

## 1. Depo yapısı

```
lirevo/
├─ Lirevo.xcodeproj            # Xcode 27 `project.xcproj` biçimi, klasörler senkronize
├─ Config/
│  ├─ App.xcconfig             # PRODUCT_NAME, PRODUCT_BUNDLE_IDENTIFIER, APP_WEBSITE, ortak ayarlar
│  ├─ Local.xcconfig.example   # DEVELOPMENT_TEAM şablonu
│  └─ Local.xcconfig           # git dışı (geliştiriciye özel)
├─ Lirevo/                     # App target (AppShell)
│  ├─ LirevoApp.swift
│  ├─ Assets.xcassets, Localizable.xcstrings, InfoPlist.xcstrings, Lirevo.entitlements
├─ LirevoTests/, LirevoUITests/
├─ LirevoKit/                  # Yerel Swift Package
│  ├─ Package.swift
│  ├─ Sources/
│  │  ├─ Core/ Persistence/ NowPlaying/ Lyrics/ Palette/ Analysis/
│  │  ├─ SceneEngine/ Rendering/ Presentation/ Platform/ Language/ Services/
│  │  ├─ CAtomics/ (C hedefi, stdatomic)
│  │  └─ Shaders/ (Metal: RimLight.metal, Lens.metal)
│  └─ Tests/ (her modül için)
├─ LockScreenBridge/           # Ayrı framework target, opsiyonel yüklenir
├─ Tools/
│  ├─ LirevoBench/             # söz isabet ve zamanlama ölçüm CLI'ı
│  └─ release.sh               # build → sign → notarize → dmg → appcast
├─ docs/ (bu 6 doküman + spikes/)
└─ Fixtures/ (örnek LRC/ELRC/TTML, test kapakları, sentetik ses)
```

Bağımlılıklar (SPM): GRDB, Sparkle. Başka üçüncü taraf bağımlılığı eklemeden önce gerekçe yazılır.

## 2. Aşamalar özeti

| Aşama | Ad | Süre | Çıktı |
|---|---|---|---|
| M0 | Spike'lar | 4–5 gün | Riskler için karar raporları |
| M1 | İskelet | 3 gün | Menü çubuğu uygulaması, modül yapısı, CI |
| M2 | Çalma izleyici + palet | 4 gün | Menüde canlı "şimdi çalıyor" + renkler |
| M3 | Ses analizi | 3 gün | Canlı FFT/beat, SyntheticPulse |
| M4 | Işık çerçevesi | 5 gün | Lumn-eşdeğeri ışık, çoklu ekran |
| M5 | Sözler | 8 gün | Sağlayıcı zinciri, zamanlama, 4 stil |
| M6 | Sahne motoru + sahneler + görünürlük | 5 gün | Presetler, Stage Modu, otomatik gizleme |
| M7 | Cam kart, ayarlar, onboarding, kısayollar | 6 gün | Tam kullanıcı deneyimi |
| M7S | Ek söz stilleri (Odak, Kolaj, Takımyıldız) — tamamlandı 2026-12-19 | 4–5 gün | 6 stil |
| M8 | Sertleştirme + dağıtım | 5 gün | Notarize dmg, Sparkle, v1.0 |
| M9 | Deneysel kilit ekranı katmanı | 4 gün | Opt-in, korumalı |
| M10 | v1.5 | 8–10 gün | Çeviri, romanizasyon, klip |

Toplam v1.0 (M0–M9): ~7–9 hafta.

---

## M0 — Spike'lar (önce riskleri öldür)

| ID | Spike | Başarı kriteri | Başarısızsa |
|---|---|---|---|
| M0-S1 | Core Audio process tap: global sistem sesi, izin akışı, macOS 14.2 / 15 / 26 | 48 kHz örnekler halka arabellekte, CPU < %1, izin metni görünüyor | ScreenCaptureKit ses yolu; o da yoksa yalnız SyntheticPulse |
| M0-S2 | Spotify + Müzik AppleScript: pozisyon doğruluğu, bildirimler, kapak, oynatıcı kapalıyken davranış | Pozisyon hatası < 50 ms interpolasyonla; oynatıcıyı istemeden açmıyor | Bildirim + daha seyrek yoklama |
| M0-S3 | LRCLIB isabet oranı: 200 parçalık korpusla (TR/EN/ES/JP/KR) | ≥ %80 senkron söz | Yerel dosya desteğini (M5-T4) öne çek, söz bulunamayan durum deneyimini güçlendir |
| M0-S4 | Onset hizalama prototipi: 20 parça üzerinde elle işaretlenmiş kelime zamanlarına karşı (**başarısız**, yedek geçerli — `docs/spikes/S4.md`) | Medyan hata ≤ 120 ms | `estimated` + dolgu animasyonuyla yetin |
| M0-S5 | Kilit ekranı üstü pencere (private SkyLight) | macOS 26 güncel build'de kilitliyken görünür, kilit açılınca temiz kapanır, çökme yok | Özellik v1'den çıkar, Sahne Modu birincil |
| M0-S6 | SwiftUI `distortionEffect` ile Fisheye performansı (5K ekran; elde yok, dahili 7,7 MP / 120 Hz'de ölçüldü, 5K açık risk — `docs/spikes/S6.md`) | 60 fps, GPU < 2 ms | Metal'de offscreen doku + lens pass |

Çıktı: `docs/spikes/S1…S6.md` (ne denendi, ölçümler, karar). **M0-S5 başarısız olsa bile plan değişmez**; çekirdek zaten Sahne Modu ve masaüstü hedefi üzerine kurulu.

---

## M1 — İskelet

| ID | Görev | Kabul kriteri |
|---|---|---|
| M1-T1 | Xcode projesi, `LirevoKit` paketi, modül hedefleri, arm64-only, min 14.2 | `xcodebuild` arm64 dışı mimari üretmiyor |
| M1-T2 | `MenuBarExtra(.window)` + `LSUIElement` + boş panel | Dock ikonu yok, panel açılıyor |
| M1-T3 | Core: `EventBus`, `HealthReporting`, `FeatureFlags`, `Logger` kategorileri | Birim testleri |
| M1-T4 | Persistence: GRDB kurulumu, migration v1 (`backend_schema.md` §2), bakım işi | Migration testleri |
| M1-T5 | Sistem Durumu paneli iskeleti (sahte servislerle) | Sahte servislerin durumu listeleniyor |
| M1-T6 | CI: GitHub Actions macOS runner, build + test | Her PR'da yeşil. Runner: `xcode-27` (proje biçimi Xcode 27 gerektirir); ad-hoc imza, uyarılar hata; arayüz testleri yalnız yerelde |
| M1-T7 | Açık kaynak depo dosyaları: `LICENSE` (GPL-3.0), `README.md` (TR+EN), `CONTRIBUTING.md`, `CODE_OF_CONDUCT.md`, `SECURITY.md`, `TRADEMARKS.md`, `.github/` şablonları | CLAUDE.md "Açık kaynak depo hijyeni" listesi tamam |

---

## M2 — Çalma izleyici + palet

| ID | Görev | Kabul kriteri |
|---|---|---|
| M2-T1 | `NowPlayingSource` protokolü + `MockSource` | Sahte zaman çizgisiyle olay üretiyor |
| M2-T2 | `SpotifySource` (bildirim + AppleScript, 750 ms zaman aşımı, ayrı kuyruk, çalışmıyorsa script yok) | Parça değişimi ≤ 300 ms |
| M2-T3 | `MusicSource` (+ iTunes Search kapak yedeği) | Aynı (oynatıcının bildiriminden sonra ölçülür; Müzik'in kendi geçişi ~260 ms) |
| M2-T4 | `PlaybackClock` (interpolasyon, seek algılama, yumuşak düzeltme, offset) | Birim test: sentetik örneklerle sapma ≤ 50 ms |
| M2-T5 | `SourceArbiter` + "kaynağı sabitle" | İki oynatıcı senaryosu testi |
| M2-T6 | Otomasyon izni durum tespiti + Sistem Ayarları derin bağlantısı | İzin reddinde çökme yok, uyarı görünüyor |
| M2-T7 | `PaletteExtractor` (OKLab k-means, roller, kontrast koruyucu, monokrom tespiti) + önbellek | 20 test kapağı için deterministik sonuç, kontrast ≥ 4.5:1 |
| M2-T8 | Menü panelinde "Şimdi çalıyor" + palet önizleme + oynatma kontrolleri | Manuel test |

---

## M3 — Ses analizi

| ID | Görev | Kabul kriteri |
|---|---|---|
| M3-T1 | `AudioTap` (process tap, kilitsiz halka arabellek, aç/kapa yaşam döngüsü) | Gerçek zamanlı iş parçacığında ayırma yok (Instruments ile doğrula; Instruments dışa aktarımı geçici ayırmaları göstermediği için `LirevoKit/Scripts/check_realtime_path.py` ile dış çağrı denetimi) |
| M3-T2 | `FFTAnalyzer` (vDSP, 32 log bant, RMS, flux) | Sentetik sinüs testleri |
| M3-T3 | `BeatTracker` + tempo | Metronom kaydında ≥ %90 vuruş tespiti (program üretimi metronom; `Tests/AnalysisTests/BeatTrackerTests.swift`) |
| M3-T4 | `EnergyEnvelope` (kısa/uzun oran) | Sentetik crescendo testi |
| M3-T5 | `SyntheticPulse` yedeği | İzin yokken `AnalysisFrame.isSynthetic = true` akıyor |
| M3-T6 | Sistem Durumu + debug overlay (bant çubukları, sadece DEBUG) | — |

---

## M4 — Işık çerçevesi

| ID | Görev | Kabul kriteri |
|---|---|---|
| M4-T1 | `OverlayWindowManager`: ekran başına `NSPanel`, tıklanamaz, tüm Space'ler, tam ekran yardımcı, `sharingType = .none` | Space değiştirince ve tam ekran uygulamada görünür |
| M4-T2 | `RimLight.metal`: kenar bandı mesh'i, yuvarlak dikdörtgen SDF, düşüş, gradient akışı | 5K ekranda GPU ≤ 1 ms |
| ~~M4-T3~~ | ~~Notch geometrisi (`safeAreaInsets`, `auxiliaryTop*Area`), sar/atla~~ Kaldırıldı (kullanıcı kararı, 2026-11-30: notch'a özel davranış kaldırıldı); uygulanıp denendi, geri alındı | — |
| M4-T4 | Animasyon modları: musicSync, idle, breathe (lyricReactive M6'da) | — (birim testler: nabız zarfı, akış hızlanması, enerji, sabit modda sıfır sürekli çizim, nefes periyodu) |
| M4-T5 | Flaş sınırlayıcı (varsayılan açık, ayarlardan kapatılabilir) | Birim test: 10 Hz kare dalga girişinde çıktı ≤ 3 flaş/sn (WCAG: flaş = iki zıt değişim; kullanıcı kararı 2026-11-30, önceki ölçüt "≤ 3 büyük değişim/sn") (`FlashLimiterTests`, geçti) |
| M4-T6 | Ekran tak/çıkar, çözünürlük değişimi | Kesintisiz yeniden kurulum (birim testler sahte ekranlarla; elle kontrol `docs/manual_tests/M4.md`) |
| M4-T7 | `PowerGovernor` + `FrameClock` (`NSScreen.displayLink`) entegrasyonu | Pilde 30 fps, ekran uyurken 0 render (birim testler + canlı ölçüm, `docs/manual_tests/M4.md`) |

Bu aşama sonunda uygulama tek başına anlamlıdır (Lumn-eşdeğeri). **İç demo.**

---

## M5 — Sözler

| ID | Görev | Kabul kriteri |
|---|---|---|
| M5-T1 | Parser'lar: LRC, Enhanced LRC, TTML, LRCLIB `lyricsfile`, düz metin (+ fixture'lar) | Bozuk girdide throw, fixture testleri (`LyricsTests`, 17 test) |
| M5-T2 | Normalizasyon (başlık/sanatçı temizleme regex listesi) | 100 vakalık tablo testi (`NormalizationTableTests`, geçti) |
| M5-T3 | Sağlayıcı zinciri + `CacheProvider` (pozitif/negatif TTL, ağ yokken negatif yazmama) | Entegrasyon testi (mock HTTP; `LyricsChainTests`, 13 test) |
| M5-T4 | `LocalFileProvider` (güvenli klasör yer imi) | — (birim testler geçici klasörlerle; uygulamaya bağlanınca elle kontrol `docs/manual_tests/M5.md`) |
| M5-T5 | `LRCLIBProvider` (get → search → puanlama, User-Agent, zaman aşımı, degraded) | LirevoBench ile isabet oranı raporu (2026-12-01: 189/200, %94,5; `docs/manual_tests/M5.md`) |
| M5-T6 | `WordTimingEstimator` (dil duyarlı hece) | TR/EN/ES hece testleri (`SyllableTests`, 84 kelime; zamanlama hatası raporu `LirevoBench timing`) |
| ~~M5-T7~~ | ~~`OnsetAligner` (vokal bandı flux, monoton DP eşleme, satır satır önbelleğe yazma)~~ Ertelendi: M0-S4 başarısız, v1'de `estimated` + dolgu (`docs/spikes/S4.md`) | — |
| M5-T8 | `LyricsTimeline`: zamana göre aktif satır/kelime/ilerleme (ikili arama) | ≤ 20 µs/sorgu (ölçülen: debug 0,48 µs, release 0,05 µs) |
| M5-T9 | Stil: Visual (en basit, ilk) | Snapshot testleri (`VisualLyricsSnapshotTests`, 5 görüntü; elle kontrol `docs/manual_tests/M5.md`) |
| M5-T10 | Stil: Fisheye (Metal; SwiftUI `distortionEffect` yolu ölçütü karşılamadı, 2026-12-02) | 60 fps; Sahne Modu'nda süreç CPU'su < %15 (M1 Pro, 60 fps; S6 başlangıç değeri %42) — ölçülen %10,6–11,5 |
| M5-T11 | Stil: Ship (3D duvar, sürüklenme; Metal, Fisheye ile ortak renderer) | — (ölçülen CPU %7,7–7,9, 60 fps) |
| M5-T12 | Stil: Fisheye Visual (M5-T13'ten sonra yapıldı, 2026-12-11; 2026-12-13'te stil kaldırıldı, simgeler Fisheye ve Ship'e ayar olarak geçti); Visual stile kelime simgeleri (2026-12-12) | — (ölçülen CPU %6,8, 60 fps; Visual simgeli %19,2, simgesiz %18,4) |
| M5-T13 | `SymbolMapper`: tohum sözlük (~300 kelime TR+EN, kendi hazırladığımız), `NLEmbedding` genişletme, SF Symbol doğrulama, önbellek | Eşleme kapsamı raporu (`Tools/LirevoBench/Results/symbols-2026-12-11.json`: en satırların %46,8'i, tr %45,2) |
| M5-T14 | Senkron düzeltme (menü kaydırıcısı + `track_offset`; saat, kayıt ve kaydırıcı M2'de yapıldı, T14'te `TrackOffsetChanged` ve Sıfırla eklendi; kısayollar M7-T5) | Parça değişince doğru offset (`NowPlayingModelTests.syncSliderFollowsTrackOffset`, `SourceArbiterTests`) |
| M5-T15 | Enstrümantal + "söz yok" + "senkronsuz söz" durumları (ara noktaları tüm stillerde; menü satırı; dosya ekle; senkronsuz yavaş kayan mod, kullanıcı kararı 2026-12-12) | — (birim testler: ara tespiti, yavaş kayan belge, menü durumları, dosya içe aktarma) |

---

## M6 — Sahne motoru, sahneler, görünürlük

| ID | Görev | Kabul kriteri |
|---|---|---|
| M6-T1 | `SceneEngine` (girdileri birleştir, `SceneFrame` üret, ≤ 0.5 ms); ışık motora taşındı, sözler değil (2026-12-13) | Benchmark testi (`SceneEngineTests.frameBudget`: ~1,7 µs/kare) |
| M6-T2 | Söze duyarlı ışık (beat + kelime nabzı + enerji yükselişi; enerji yükselişi M4-T4'ten) | Görsel inceleme (birim testler: kelime nabzı zarfı, max(vuruş, kelime), motorun kelime başlangıçları, atlamada nabız yok) |
| M6-T3 | `Scene` modeli, `.lirevoscene` JSON, doğrulama, içe/dışa aktarma, 4 hazır sahne (sahnenin uygulanması ayar arayüzüyle M7'de) | Şema testleri (eksik/bilinmeyen alan, yüksek sürüm): `SceneFileTests`, `SceneStoreTests` |
| M6-T4 | `LockStateMonitor`, ekran uyku (M4-T7'de yapıldı), `DisplayAwake` | 50× kilit/aç döngüsünde sızıntı yok (`LockAndAwakeTests.fiftyLockCyclesDoNotLeak`, gerçek IOKit iddiası sayılarak) |
| M6-T5 | `VisibilityPolicy` durum makinesi (`app_flow.md` §6) | Tüm geçişler için tablo testi (`VisibilityPolicyTests`: 19 geçiş, her durum erişilebilir, çıktı tablosu; `VisibilityCoordinatorTests`) |
| M6-T6 | `ForegroundAppMonitor` + otomatik gizleme kuralları + panik gizle (⌃⌥⌘H, Carbon; kısayol ayarları M7-T5) | Zoom/Keynote senaryoları (`AutoHideRulesTests.scenarios`, `VisibilityCoordinatorTests.autoHideAndPanic`) |
| M6-T7 | `StageHost` (Sahne Modu): tam ekran, bulanık kapak zemin, girişle kapanma, boşta tetikleme (kart M7'de) | — (birim testler: `StageControllerTests`) |

---

## M7 — Cam kart, ayarlar, onboarding, kısayollar

| ID | Görev | Kabul kriteri |
|---|---|---|
| M7-T1 | `GlassCard` (macOS 26 `glassEffect`, 14–15 materyal yedeği), kontroller | Her iki OS'ta görsel doğrulama (kullanıcı macOS 27'de; 14–15 zemini yalnız snapshot `card-*-fallback.png` ile) |
| M7-T2 | Menü paneli tamamı (`ui_ux_brief.md` §4); etkin sahne canlı ayarlara bağlandı (`SceneApplier`) | — (birim testler: `MenuScenesTests`) |
| M7-T3 | Ayarlar penceresi 7 sekme, canlı uygulama, Önizle. İki parça (kullanıcı kararı 2026-12-13): 1. parça Sahneler, Sözler, Işık, Kart, Gelişmiş; 2. parça söz yazı tipi/boyut/konum, renkler, Ekranlar, Önizle | — (birim testler: `SettingsModelTests`, `SettingsPart2Tests`) |
| M7-T4 | Onboarding 4 adım (sahne adımında görünürlük seçimi) + canlı demo sahne (telifsiz sentetik söz zaman çizgisi) | İzin reddi yolları test edildi (`OnboardingTests.denialPaths`) |
| M7-T5 | Global kısayollar (Carbon) + çakışma uyarısı | — (birim testler: `ShortcutTests`) |
| M7-T6 | App Intents (Sahne seç, Sahne Modu, Işık aç/kapa, Stil değiştir; ayrıca senkron, prd N-06) | Shortcuts'ta görünüyor (birim testler: `IntentTests`) |
| M7-T7 | Erişilebilirlik: Hareketi Azalt, Kontrastı Artır, VoiceOver etiketleri | Kontrol listesi (`docs/manual_tests/M7.md`; birim testler: `AccessibilityTests`) |
| M7-T8 | Yerelleştirme TR/EN | Eksik anahtar yok (`CatalogCompletenessTests`: üç katalogda her çevrilecek anahtarın Türkçesi var, biçim belirteçleri uyuşuyor; `xcodebuild -exportLocalizations` taraması) |
| M7-T9 | Girişte başlat (`SMAppService`) | — (birim test: `SettingsPart2Tests.launchAtLogin`) |

---

## M7S — Ek söz stilleri

Kullanıcı kararı (2026-12-18): M8'den önce söz stilleri çoğaltılır. Önerilen 7 aday değerlendirildi; kalan üçü mevcut stillerden belirgin farklı, masaüstünde okunur ve ortak bir kelime çizimiyle yapılabilir.
- Elenenler: Terminal/IDE (yazı tipini yok sayar, sözle ilgisiz süs), Poster/Editorial (tam ekran açık zemin ve flaş masaüstünde göz alır), Nabız (dalgalı yazı dikkat dağıtır; ileride ritim ayarı olabilir), Neon (sahne ayarıyla yapılabilir).
- Ortak kurallar: senkronsuz sözde Fisheye yolu (sade kayan satırlar), enstrümantal arada üç nokta (`MetalLyricsView`), Hareketi Azalt'ta yalnız opaklık geçişi.

| ID | Görev | Kabul kriteri |
|---|---|---|
| M7S-T1 | Kelime çizimi (satır dokusundan kelime dörtgeni: konum, ölçek, dönme, eğiklik, mip bulanıklığı, yönlü/radyal hareket bulanıklığı) + **Odak** stili (aktif kelime büyük, önceki 3 kelime yukarıda küçülüp bulanıklaşır) + stil seçici 3 sütunlu ızgara | Snapshot'lar, GPU < 2 ms; elle kontrol listesi (`docs/manual_tests/M7S.md`) |
| M7S-T2 | **Kolaj** stili: aynı yığın, aktif kelime eğik pastel kâğıt şeritte, geçmiş kelimeler çıplak | Snapshot'lar; elle kontrol |
| M7S-T3 | **Takımyıldız** stili: yıldız haritası; kelimeler dağılmış yıldızlar ve küçük etiketler, ardışık yıldızlar çizgiyle bağlı, ağ satırlar boyunca büyür (kullanıcı kararı 2026-12-19), aktif kelimede nişangâh | Snapshot'lar; elle kontrol |

---

## M8 — Sertleştirme ve dağıtım

| ID | Görev | Kabul kriteri |
|---|---|---|
| M8-T1 | Performans geçişi: Instruments, `os_signpost`; bütçeler (`trd.md` §6) | Ölçüm raporu `docs/manual_tests/M8.md`; %5 hedefi gerçekçi değildi, bütçe ölçüme göre güncellendi; Verimli/Akıcı ayarı ve boş kare atlama (kullanıcı kararı 2026-12-19) |
| M8-T2 | Hata enjeksiyonu testleri: her alt sistemi tek tek kapat (`app_flow.md` §13) | Hiçbirinde çökme yok, beklenen düşük mod (`LIREVO_FAULTS`, `FaultInjectionTests`; elle `docs/manual_tests/M8.md`) |
| M8-T3 | `CapabilitiesService` (imzalı JSON, son geçerli kopya) | İmza bozuk dosya reddediliyor (`CapabilitiesServiceTests`); açık: anahtar üretimi ve barındırma adresi (kullanıcı), ardından canlı deneme (`docs/manual_tests/M8.md`) |
| ~~M8-T4~~ | Kaldırıldı: lisans sistemi yok (açık kaynak) | — |
| M8-T5 | Sparkle (EdDSA, appcast, kilitliyken ertele) | Eski sürümden güncelleme testi |
| M8-T6 | `release.sh`: arşiv → Developer ID imza → notarize → staple → dmg → appcast | Temiz bir Mac'te Gatekeeper uyarısız açılış |
| M8-T7 | Teşhis paketi (maskeli) | — |
| M8-T8 | Beta (10–20 kişi), geri bildirim döngüsü | Çökme oranı < %0.5 oturum |

---

## M9 — Deneysel kilit ekranı katmanı

M0-S5 başarılıysa yapılır; değilse v1.5'e veya iptale kayar.

| ID | Görev | Kabul kriteri |
|---|---|---|
| M9-T1 | `LockScreenBridge` hedefi (LirevoKit içinde ayrı modül; ayrı framework yerine — aynı izolasyon, Xcode projesi değişmez): tüm private çağrılar tek dosyada (`SkyLightAPI.swift`), `dlsym` ile dinamik | Sembol yoksa `unsupported`, çökme yok (birim testler: `LockScreenBridgeTests`, `ModuleGraphTests.privateAPIOnlyInBridge`) |
| M9-T2 | OS build allowlist + `capabilities.json` engel listesi + `lockscreen_probe` tablosu | — (birim testler: `LockScreenEligibilityTests`, `LockScreenProbeStoreTests`); yeni build allowlist'e elle doğrulamayla girer (`docs/manual_tests/M9.md`) |
| M9-T3 | Öz-test akışı (`app_flow.md` §7) | Başarısızlıkta kalıcı devre dışı + Stage önerisi (birim testler: `LockScreenActivationTests`; öneri metni ve arayüz M9-T5) |
| M9-T4 | Kilitliyken etkileşim yok (kart salt bilgi), kilit açılışında temiz kapanma | 100× kilit döngüsü (birim testler: `LockScreenHostTests`; elle test T5 ile birlikte, `docs/manual_tests/M9.md`) |
| M9-T5 | Ayarlarda "Deneysel" bölümü + uyarı metinleri | Elle kontrol (T4 ile birlikte, `docs/manual_tests/M9.md`); bayrak açıldı |
| M9-T6 | (Değerlendirme) Bridge'i XPC yardımcı sürece taşıma | Karar notu: `docs/decisions/M9-T6-xpc.md` — taşınmaz (yalıtım bu API'de çalışmıyor); yerine kilitliyken çökme koruması uygulandı |

---

## M10 — v1.5

| ID | Görev |
|---|---|
| M10-T1 | `Translator` (Translation framework, macOS 15+; 14'te gizli), satır önbelleği, çeviri satırı UI |
| M10-T2 | `Romanizer` (Japonca `CFStringTokenizer`, diğerleri `.toLatin`) |
| M10-T3 | `ClipBuffer` (30 sn sahne kaydı + opsiyonel PCM, yalnız bellekte) |
| M10-T4 | Offscreen render + `AVAssetWriter` (9:16, 1:1), ilerleme UI, paylaşım menüsü |
| ~~M10-T5~~ | Kaldırıldı: ticari söz sağlayıcı uygulanmaz |

---

## 3. Definition of Done (her görev)

- [ ] Kod derleniyor, Swift 6 strict concurrency uyarısı yok
- [ ] Birim testleri yazıldı ve geçiyor
- [ ] Servisse: `HealthReporting` uygulandı, Sistem Durumu'nda görünüyor
- [ ] Hata yolu düşünüldü: alt sistem başarısız olursa ne olur? (`app_flow.md` §13 güncellendi)
- [ ] Kullanıcıya görünen metinler `Localizable.xcstrings` içinde (TR + EN)
- [ ] Hareketi Azalt / Kontrastı Artır etkisi kontrol edildi (görsel değişikliklerde)
- [ ] Performans bütçesi aşılmadı (render değişikliklerinde)

## 4. Karar bekleyen konular (geliştirmeyi durdurmaz)

| Konu | Ne zamana kadar | Varsayılan |
|---|---|---|
| Klipte şarkı sesi | M10 | Varsayılan kapalı |
| Çökme raporlama | M8 | Yok (yalnız teşhis paketi) |
| Söz gösterimi için hukuki görüş | Kamuya açık v1.0 sürümünden önce | — |

Kapatılan kararlar:
- Dağıtım modeli: açık kaynak, GPL-3.0-or-later; lisans anahtarı yok (M8-T4 kaldırıldı).
- Ürün adı / bundle ID / alan adı: `Lirevo`, `app.lirevo`, `https://lirevo.app` (`Config/App.xcconfig`).
- Ticari söz sağlayıcı: uygulanmaz (M10-T5 kaldırıldı); `LyricsProvider` genişletmeye açık.

## 5. İlk hafta için önerilen sıra

1. Gün 1: M1-T1, M1-T2 (iskelet çalışsın, menü ikonu görünsün).
2. Gün 2: M0-S2 (AppleScript) + M0-S1 (ses tap).
3. Gün 3: M0-S3 (LRCLIB korpus) + M0-S6 (Fisheye performansı).
4. Gün 4: M0-S5 (kilit ekranı) + M0-S4 (hizalama prototipi başlangıcı).
5. Gün 5: Spike raporlarını yaz, gerekirse bu planı güncelle, M1'in kalanına geç.

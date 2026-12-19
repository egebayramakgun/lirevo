# M9-T6 — Kilit ekranı köprüsünü XPC yardımcı sürece taşıma: karar notu

| Alan | Değer |
|---|---|
| Tarih | 2026-12-19 |
| Durum | Kabul edildi (kullanıcı, 2026-12-19): taşınmaz, aynı süreçte kalır; çökme koruması uygulandı |
| İlgili | `docs/trd.md` §4.7 `LockScreenHost` kural 5, `docs/spikes/S5.md`, `docs/manual_tests/M9.md` |

## Soru

`LockScreenBridge`'in SkyLight (private) çağrıları uygulamanın kendi sürecinde çalışıyor. Bir macOS güncellemesi bu çağrıları bozarsa Lirevo çökebilir. Çağrıları ayrı bir XPC yardımcı sürece taşımak bu riski yalıtır mı, maliyetine değer mi?

## Bulgular

1. **Yalıtım bu API'de işe yaramıyor.** Pencereyi alana taşıyan çağrı (`SLSSpaceAddWindowsAndRemoveFromSpaces`) bir pencere sunucusu bağlantısıyla çalışır; bağlantı sürece aittir. Yardımcı süreç kendi bağlantısıyla Lirevo'nun pencerelerini taşıyamaz: başka sürecin pencerelerini yönetmek yalnız sistem süreçlerine (Dock, WindowServer) açık bir yetki. Yardımcı ancak pencereleri **kendisi** çizerse işe yarar. Bu, ışığı ve sözleri (Metal, palet, zaman çizelgesi) ikinci bir süreçte yeniden kurmak ve aralarında kare kare durum taşımak demek.
2. **Çağrı sayısı ve yüzeyi küçük.** Kilit başına 4 çağrı (alan oluştur, seviye, göster, pencere ekle), kilit açılınca 2 (gizle, kaldır); etkinleştirmede bir kez öz-test. Sürekli (kare kare) private çağrı yok.
3. **Gözlenen kararlılık.** S5 (27.2.1, 5 döngü; 27.3, 2 döngü) ve M9 elle testleri (27.3, dört tur, 10'ar döngü): çökme yok.
4. **Mevcut korumalar** zaten olası bozulmaların çoğunu karşılıyor:
   - Sembol kaybolursa: hiçbir çağrı yapılmaz, "desteklenmiyor" (M9-T1).
   - Yeni macOS build'i: elle doğrulanana kadar katman açılmaz (allowlist, M9-T2).
   - Bilinen kötü build: `capabilities.json` ile uzaktan kapatılır (M9-T2).
   - Varsayılan kapalı, kullanıcı uyarıyla açar; alan açılamazsa o kilit gizli ve tek seferlik uyarı (M9-T3/T4/T5).
5. **XPC'nin maliyeti:** ayrı hedef ve imzalama (Developer ID, notarize; M8 dağıtımını büyütür), süreç yaşam döngüsü ve yeniden bağlanma, iki süreçte çizim ve senkron. Kazanç (1. madde) ise ancak bütün kilit ekranı çizimi taşınırsa gelir.

Kalan açık risk: allowlist'teki bir build'de çağrının **anlamı** değişip çökmeye yol açması (sembol var, davranış farklı). Bu durumda Lirevo her kilitte çöker ve kullanıcı nedenini bilemez.

## Öneri

- **v1 ve v1.5'te XPC'ye taşınmasın.** Plan M9-T6 "karar notu" olarak kapanır; `trd.md` kural 5 buna göre güncellenir.
- **Yerine çökme koruması (küçük, aynı süreçte):** host alanı açmadan önce bu build için "kilit oturumu sürüyor" işareti bırakır, kilit açılınca siler. Uygulama açılışta işareti bulursa (kilitliyken çökmüş demektir) bu build için öz-test kaydını `failed` ("kilitliyken çöktü") yapar ve katmanı kapatır; Ayarlar'da neden görünür, Sahne Modu önerilir. Böylece bozuk bir build en çok bir kez çöker.
- Uygulama (2026-12-19): `LockScreenHost` alan açmadan önce `lockScreen.inSession` = OS build yazar, kilit açılınca (ve alan açılamazsa, normal kapanışta) siler. `LockScreenActivation` kurulurken işareti eşzamanlı okuyup siler (bu oturumun kilidiyle karışmaz); `refresh()` o build için `failed` ("crashed while locked") yazar. Ayarlar'da ayrı metin ve "Yeniden Dene" (kayıt silinip öz-test tekrarlanır). Testler: `LockScreenActivationTests.crashWhileLockedDisablesBuild`, `LockScreenHostTests`.
- Yeniden değerlendirme koşulu: sahadan kilitliyken çökme raporu gelirse ya da Apple bu çağrıları yalnız ayrıcalıklı süreçlere kısıtlarsa.

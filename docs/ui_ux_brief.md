# UI/UX Brief — Lirevo

> Görsel ve etkileşim tasarımı. Uygulamanın kendisi neredeyse görünmez; asıl ürün müziğe eşlik eden sahnedir.

---

## 1. Tasarım ilkeleri

1. **Sahne önce gelir.** Arayüz yalnızca sahneyi ayarlamak içindir. Menüler küçük, hızlı ve sessizdir.
2. **Albüm yönetir.** Varsayılan olarak renk, ton ve enerji çalan müzikten gelir. Kullanıcı isterse kontrolü alır.
3. **Asla göz yormaz.** Yumuşak geçişler, flaş sınırı, okunabilir kontrast. Işık mekânı doldurur ama bağırmaz.
4. **Bozulduğunda bile güzel görünür.** Söz yoksa ışık; ses analizi yoksa yumuşak nabız; kapak yoksa sahnenin kendi renkleri. Kullanıcı hata ekranı görmez, daha sade bir sahne görür.
5. **macOS yerlisi.** SF Pro, SF Symbols, sistem materyalleri, macOS 26'da Liquid Glass. Özel kontrol yerine sistem kontrolü.

## 2. Marka ve ton

- Ad: Lirevo. Kodda ve metinlerde sabit yazılmaz; `PRODUCT_NAME`'den okunur (`Localizable.xcstrings` içinde `%@`). Menü ikonu: yarım halka içinde tek bir nota/ışık noktası (SF Symbol tabanlı özel şablon görsel, 18×18 pt, template rendering).
- Dil tonu: Kısa, sıcak, teknik terimsiz. "Sistem sesi analiz edilemiyor" değil, "Işık şimdilik sözlerin ritmini izliyor."
- Diller: Türkçe, İngilizce. Tüm metinler `Localizable.xcstrings`.

## 3. Bilgi mimarisi

```
Menü çubuğu paneli
├─ Şimdi çalıyor (kapak, başlık, sanatçı, ◀◀ ▶ ▶▶)
├─ Sahneler (yatay kaydırılan kartlar)
├─ Hızlı geçişler: Işık · Sözler · Kart · Sahne Modu
├─ Söz stili: Ship · Fisheye · Visual · Odak · Kolaj · Takımyıldız (dörde kadar tek sıra, fazlası 3 sütunlu ızgara)
├─ Senkron: kaydırıcı ±2 sn
└─ Ayarlar… · Sistem Durumu · Çıkış

Ayarlar penceresi (tek pencere, kenar çubuklu)
├─ Sahneler
├─ Sözler
├─ Işık
├─ Kart
├─ Ekranlar
├─ Kısayollar
└─ Gelişmiş
```

## 4. Menü çubuğu paneli

- Boyut: 340 pt genişlik, içeriğe göre yükseklik (maks. 560 pt).
- Materyal: sistem menü materyali; macOS 26'da Liquid Glass.
- Üst bölüm (Şimdi çalıyor): 56×56 pt kapak (8 pt köşe), başlık (13 pt semibold), sanatçı (12 pt secondary), kaynak rozeti (Spotify/Müzik, 10 pt). Oynatma kontrolleri SF Symbols, 28 pt hedef alanı.
- Sahne kartları: 96×64 pt, canlı mini önizleme (statik görsel + aktif sahnede hafif animasyon), alt yazı 11 pt. Seçili kart 2 pt vurgu çerçevesi (palet primary rengi).
- Hızlı geçişler: 4 adet ikon+etiket düğmesi, 2×2 ızgara; açık durumda dolgu.
- Söz stili: segment kontrol.
- Söz durumu satırı (yalnız söz gösterilemezken, Şimdi çalıyor bölümünün altında): ikon + 11 pt ikincil metin + küçük düğme. "Bu şarkı için söz bulunamadı · Dosya ekle…", "Bu şarkının yalnız senkronsuz sözü var · Yine de göster / Gizle", "Sözlere şu an ulaşılamıyor".
- Kart hızlı geçişi masaüstü kartını açar/kapatır: açık `always`, kapalı sahnenin değeri (Sahne Modu ve kilitte kart sürer; kullanıcı kararı 2026-12-13).
- M7-T2 uygulaması: menüdeki hızlı geçişler ve stil seçici, seçili sahnenin üstüne geçici geçersiz kılmadır; başka sahne seçilince sahnenin değerleri gelir. Sahne kartındaki önizleme çizimdir: ışık kalınlığı ve parıltısı, stilin satır düzeni, palet rengi.
- Senkron kaydırıcı: ortada sıfır işareti, değer etiketi "+0.3 sn", çift tıklama sıfırlar; düzeltme varken sağında Sıfırla düğmesi (↺).
- Alt satır: metin düğmeleri.
- Uyarı durumu: Bir alt sistem `unavailable` ise panelin en üstünde tek satırlık sarı bilgi şeridi, tıklanınca Sistem Durumu açılır.

## 5. Onboarding

- Pencere 640×480 pt, ortada, kenarsız başlık çubuğu.
- Arka planda **canlı demo sahne**: gömülü telifsiz demo zaman çizgisi (sentetik sözler: "Işık / yavaşça / yükselir…") ile ışık ve Fisheye stilinde sözler. Kullanıcı daha hiçbir izin vermeden ürünün ne yaptığını görür.
- Adım göstergesi: 4 nokta (Hoş geldin · Otomasyon · Sistem sesi · Sahne).
- Her izin adımı: ne istediğimiz (tek cümle), neden (tek cümle), ne istemediğimiz (örn. "Mikrofon kullanılmaz"), "İzin ver" (birincil) ve "Şimdilik geç" (ikincil).
- Sahne seçimi adımı: 4 büyük kart, üzerine gelince demo sahne o presete geçer. Altında görünürlük seçimi (segment): **Her zaman** (varsayılan) / **Sadece Sahne Modu'nda**.
- Uygulama (M7-T4):
  - Adım paneli demo sahnenin üstünde, altta. Demo ışığı pencere içinde bir kenar parıltısıdır (masaüstü ışığı değil).
  - Sözler sahnenin stilinde, telifsiz 6 satır, İngilizce (`DemoLyrics`; kullanıcı kararı 2026-12-13).
  - Ayarlar > Gelişmiş'te "Hoş geldin rehberini yeniden göster" var.
  - Bitişteki "Bir şarkı aç" ipucu balonu henüz yok.

## 6. Ayarlar penceresi

Genel: 720×520 pt, `NavigationSplitView`, sağda form. Her değişiklik **canlı** uygulanır (Kaydet düğmesi yok). Sağ üstte "Önizle" düğmesi: 5 sn boyunca masaüstünde sahneyi gösterir (görünürlük modu "Her zaman" olmayan kullanıcılar için).

Uygulama durumu (M7-T3):
- **1. parça (2026-12-13):** Sahneler, Sözler (stil, simgeler), Işık, Kart, Gelişmiş (görünürlük modu, ekranı uyanık tut, boşta Sahne Modu, otomatik gizleme ve özel liste, Sistem Durumu).
- Kullanıcı kararı: hazır sahnede yapılan ilk değişiklik "<ad> (düzenlendi)" kopyasını oluşturup etkinleştirir.
- **2. parça (2026-12-13):** söz yazı tipi, ağırlık, boyut ve konumu; renkler (albüm/elle anahtarı, doygunluk); Ekranlar; Önizle.
  - Boyutlar: S 32, M 38, L 44, XL 54 pt. Sahne Modu'nda yükseklik %7 × boyut/L.
  - Konumlar: orta; alt (ekranın %6'sı yukarıda); sol alt ve sağ alt köşe (satır genişliği ekranın %40'ı).
  - Elle renk anahtarı beş rol için ortaktır.
  - Ekranlar sekmesi uygulama ayarıdır (`screens.config`, `lyrics.screen`), sahneye bağlı değildir.
  - Söz kaynakları listesi ve önbellek temizleme henüz yok.
- Kısayollar sekmesi M7-T5'te; çeviri v1.5'te; deneysel kilit ekranı M9'da; girişte başlat M7-T9'da; güç seçenekleri ayrıca.

### 6.1 Sahneler
- Izgara: hazır sahneler (kilitli ikon, çoğaltılabilir) + kullanıcı sahneleri.
- İşlemler: Yeni, Çoğalt, Yeniden adlandır, Sil, İçe aktar (`.lirevoscene`), Dışa aktar.
- Hazır sahneler:

| Sahne | Söz stili | Işık | Renk | Hareket |
|---|---|---|---|---|
| Sinema | Fisheye | İnce (6 pt), glow 40 | Albüm | Yumuşak, söze duyarlı |
| Kulüp | Ship | Kalın (40 pt), glow 80 | Albüm, doygunluk +%15 | Ritim, yüksek |
| Sessiz | Visual | Çok ince (2 pt), glow 20 | Albüm, düşük doygunluk | Sabit nefes |
| Odak | Kapalı | İnce (4 pt), glow 30 | Albüm | Sabit idle |

Kodda karşılıkları (`Scene.builtins`, M6-T3):

| Sahne | Animasyon | Yoğunluk | Doygunluk | beatWeight / wordWeight | Sallanma |
|---|---|---|---|---|---|
| Sinema | `lyricReactive` | 80 | 0 | 0,5 / 0,4 | açık |
| Kulüp | `musicSync` | 90 | +0,15 | 1,0 / 0,4 | açık |
| Sessiz | `breathe` | 60 | −0,2 | 0,3 / 0,2 | kapalı |
| Odak | `idle` | 70 | 0 | 0,3 / 0,2 | kapalı |

### 6.2 Sözler
- Stil (4 kart, canlı küçük önizleme).
- Yazı tipi: SF Pro Display / SF Pro Rounded / New York (serif) / SF Mono. Ağırlık: Regular–Heavy.
- Boyut: S / M / L / XL (Sahne Modu'nda otomatik büyür).
- Konum (masaüstü hedefi için): Orta / Alt / Sol alt köşe / Sağ alt köşe.
- Renkler: Söz · Vurgu · İkincil (renk kuyuları) + "Albümden otomatik" anahtarı. Elle modda beş rolün (bu üçü + Işık sekmesindeki iki ışık rengi) her biri ayrı ayarlanır; albüm modundaki eşleme `backend_schema.md` §5.1.
- Simgeler (Visual stilleri için): Açık/Kapalı, "Emoji tercih et" anahtarı.
- Çeviri satırı (v1.5): Kapalı / hedef dil seçimi. Romanizasyon: Kapalı / Açık.
- Söz kaynakları: sıralanabilir liste (Yerel dosya, LRCLIB), yerel klasör seçici, "Söz önbelleğini temizle".

### 6.3 Işık
- Canlı mini ekran önizlemesi (MacBook silüeti).
- Animasyon: Müzik senkronu / Söze duyarlı / Sabit idle / Nefes.
- Gradient: 1 renk / 2 renk; oran kaydırıcısı (Primary %60 / Secondary %40).
- Kalınlık (1–120 pt), Glow (0–100), Yoğunluk (0–100).
- "Albüm rengini geçersiz kıl" + iki renk kuyusu.
- Güvenlik: "Yumuşak flaş koruması" (varsayılan açık, kapatılırsa onay iletişim kutusu). "Flaş sınırlayıcı" (saniyede en fazla 3 flaş; varsayılan açık, kapatılırsa ışığa duyarlılık uyarısı içeren onay iletişim kutusu; kullanıcı kararı, 2026-11-30).

### 6.4 Kart
- Göster: Hiçbir zaman / Kilitliyken ve Sahne Modu'nda / Her zaman.
- Konum: Alt orta / Sol alt / Sağ alt.
- Boyut: Kompakt / Geniş. Kontrolleri göster (yalnız masaüstü ve Stage'de etkileşimli).

### 6.5 Ekranlar
- Algılanan ekranlar listesi, her biri için: Işık açık/kapalı, Sözler açık/kapalı, "Sözlerin ana ekranı".

### 6.6 Kısayollar
| Eylem | Varsayılan |
|---|---|
| Sahne Modu | ⌃⌥⌘S |
| Panik gizle | ⌃⌥⌘H |
| Sonraki söz stili | ⌃⌥⌘L |
| Işığı aç/kapat | ⌃⌥⌘I |
| Senkron −/+ 100 ms | ⌃⌥⌘← / ⌃⌥⌘→ |
| Sonraki sahne | ⌃⌥⌘N |

### 6.7 Gelişmiş
- Dil: Sistemle aynı / English / Türkçe (kullanıcı isteği 2026-12-15). Uygulamanın kendi `AppleLanguages` değeri; yeniden başlatınca geçerli, "Şimdi yeniden başlat" düğmesi.
- Görünürlük modu: Her zaman (varsayılan) / Sadece Sahne Modu'nda / Kilit ekranı ve Sahne Modu (`lockedOnly`; yalnız deneysel kilit ekranı katmanı açıkken listelenir; katman kapatılınca Sadece Sahne Modu'na döner — kullanıcı isteği 2026-12-19, eski ad "Sadece kilitliyken").
- Kart düğmeleri Sahne Modu'nda gösterilmez: fare hareketi sahneyi kapatır (M9 elle test, 2026-12-19). Kilit ekranında kart hiç yoktur (yalnız ışık ve sözler): parola alanının üstüne geliyordu, kilitte kısa bir git-gel yapıyordu (kullanıcı kararı 2026-12-19). Sahne Modu kilit ekranına taşınmaz: kilitlenince kapanır.
- Ekranı uyanık tut (müzik çalarken).
- Boşta kalınca Sahne Modu: Kapalı / 1–30 dk.
- Otomatik gizle: Tam ekran uygulamalarda, video görüşme uygulamalarında, sunumlarda (her biri anahtar) + özel uygulama listesi.
- Performans (M8-T1): "Fişteyken kare hızı": Verimli (30 fps, varsayılan) / Akıcı (60 fps). Pilde gri ve her zaman 30 fps ("Pildeyken … her zaman 30 fps kullanır."). Düşük Güç Modu ve ısınmada 24 fps, ışık sadeleşir.
- **Deneysel** (M9-T5, ayrı bölüm): Kilit ekranında göster. Açarken uyarı (belgelenmemiş macOS arayüzleri, güncellemede bozulabilir; kilitli ekrana bakan herkes görür) → öz-test ("Kontrol ediliyor…") → "Açık. Denemek için ⌃⌘Q" ya da turuncu neden + "Sahne Modu'nu aç" önerisi. Altta not: pildeyken macOS kilitten kısa süre sonra ekranı kapatır. Menüde tek seferlik uyarı satırı: katman son kilitte açılamadıysa.
- Girişte başlat.
- Teşhis: Sistem Durumu'nu aç, Teşhis paketini kopyala.

## 7. Sahne bileşenlerinin görsel spesifikasyonu

### 7.1 Çerçeve ışığı
- Ekranın fiziksel köşe yarıçapını takip eder (dahili ekran yarıçapı yaklaşık değer tablosu; harici ekranlarda 0).
- Düşüş eğrisi: `I(d) = exp(-d / (glow × 0.6 + 4))`, kalınlık bandı içinde tam yoğunluk.
- Gradient kenar boyunca akar (saat yönünde, döngü 12 sn); ritim vuruşunda akış hızı anlık 1.6×.
- Nabız: atak 40 ms, sönüm 280 ms (ease-out). Yumuşak modda atak 90 ms, sönüm 450 ms, genlik ×0.6.
- Işık notch'u dikkate almaz (kullanıcı kararı, 2026-11-30: notch'a özel davranış kaldırıldı).

### 7.2 Söz stilleri

| Stil | Düzen | Aktif kelime | Geçmiş kelimeler | Gelecek kelimeler |
|---|---|---|---|---|
| Ship | Satırlar dikey duvar, 3D eğim 18°, yavaş sürüklenme (Y ekseni ±6°, 20 sn) | Vurgu rengi, ölçek 1.06, hafif glow | Söz rengi %90 opak | İkincil renk %45 |
| Fisheye | Dikey yığın, merkez satır büyük, dışbükey eliptik lens (güç 0.35; dikey yarıçap yüksekliğin %40'ı, yatay satır genişliğinin %60'ı) | Merkezde, en büyük, vurgu rengi | Yukarı kayar, lens dışında küçülür | Aşağıda, küçük |
| (Kelime simgeleri, her stilde açılıp kapanır) | Fisheye ve Ship'te satır sonunda, Visual'da kelimenin yanında | + simge 1.2× pop | Simge %40 opak (odaktaki satırda tam) | Simge gizli |
| Visual | Düz 2–3 satır, ortalı | Vurgu rengi + yanında simge pop (yay, 220 ms) | Söz rengi; simge söz rengi %40 (satır bitince) | İkincil; simge ikincil renk %35, 0.85× |
| Odak (M7S-T1) | Satırın söylenen kelimeleri dikey yığın; odak noktası görünüm yüksekliğinin %60'ı, kelimeler eksenin sırayla iki yanına (%14) dağılır. Yığın satır başına: yeni satırın ilk kelimesinde önceki satır 350 ms'de yukarı çıkıp söner | Tek başına, söz boyunun 1,6 katı, vurgu rengi, hafif parıltı. Gelişte vuruş 1,18 → 1 (200 ms; `estimated` 1,1, 240 ms) ve radyal hareket bulanıklığı (120 ms; `estimated` 200 ms, daha hafif) | Yay ile (response 0,22) yukarı itilir; ölçek ~0,63 / 0,46 / 0,37, solar, mip bulanıklığı (bir önceki yarım düzey, sonra her basamakta bir); itilirken dikey hareket bulanıklığı. En çok 3 önceki kelime; renk söz renginden ikincile | Görünmez (zamanı gelince belirir) |
| Kolaj (M7S-T2) | Odak'ın yığını, en çok 3 kelime; odak noktası yüksekliğin %62'si. Her kelime ±2–6° eğik, kabaca beşte biri italik görünümde, eksenin iki yanına (%10) kayık; hepsi kelimeden türetilir | Söz boyunun 1,4 katı, en az kalın; vurgu renginin krem kâğıda doğru pastel hâli bir şeritte (kenarları yamuk ve tırtıklı, sağ altta gölge), şerit üstünde koyu mürekkep (≥ 4,5:1; koyu vurguda şerit en az 0,4 göreli parlaklığa açılır). Yapıştırma vuruşu 1,14 → 1 (160 ms; `estimated` 1,08, 200 ms), anında belirir | Şerit itilirken söner (derinlik 0,3'te), kelime çıplak; ölçek ~0,74 / 0,62, söz renginden ikincile, bulanıklık yok | Görünmez |
| Takımyıldız (M7S-T3) | Yıldız haritası: her kelime alana serbestçe dağılmış küçük, dört köşeli bir yıldız (işaretçideki yıldızın kısa ışınlı hâli), etiketi sağ altında; ardışık yıldızlar ince düz çizgiyle bağlı (160 ms'de uzar), çizgiler kesişebilir. Ek bağlantılar: üçüncü yıldızdan sonra her yıldız %45 olasılıkla ardışık olmayan en yakın yıldıza daha soluk (%55) çizgiyle bağlanır, yıldız başına en çok 3 çizgi; üçgenler ve kapalı şekiller takımyıldız görüntüsü verir. Yer önceki yıldızdan rastgele yönde, alanla orantılı uzaklıkta; aktif boydaki yazı önceki etiketlere değmez, boş yere yayılır. Ağ satırlar boyunca büyür: kümede en çok 18 düğüm (küçük alanda daha az), satır bölünmez, 5 sn'lik aradan sonra yeni küme; yeni kümede eski ağ 500 ms'de söner. Yerleşim kümeden türetilir | Söz boyunun 1,5 katı, söz renginde, hafif vurgu parıltısı; aktif yıldızda işaretçi (ince çember, içinde uzun ışınlı dört köşeli beyaz yıldız ve parlak çekirdek, vurgu renginde hafif hale; yarıçap aktif sıra yüksekliğinin 0,42'si), kelime çemberin sağ altında. İşaretçi öncekinden yayla kayar (0,35 / 0,8). `exact` 60 ms'de, `estimated` kelime süresinin ilk yarısında belirir | Etiket boyu 0,34× (satır sonu çapa 0,46×); odaktaki satırda %80, önceki satırlarda %60 opak | Görünmez (zamanı gelince yıldız ve çizgi doğar) |

- Kelime "yanma" animasyonu: `exact/aligned` → 60 ms renk geçişi + soldan sağa maske. `estimated` → kelime süresi boyunca soldan sağa dolma (karaoke dolgusu), keskin geçiş yok.
- Visual'da simge eşleşen kelimenin hemen sağında, satır boyunca yeri ayrılı (çıkınca kelimeler kaymaz). Söylenmeden önce soluk görünür; gizli olsaydı satır ortasında boşluk kalırdı (M5-T12 ek işi, 2026-12-12).
- Takımyıldız: simge etiketin sağında. Kullanıcı kararı (2026-12-19, kullanıcının kendi tasarım görselleri): ilk sürümün soldan sağa dalgası istenen görünüm değildi, serbest yıldız haritası, artı çizgisiz çember + yıldız işaretçisi ve ek bağlantılar istendi; okuma sırasını parlak ana zincir ve işaretçi taşır. Hareketi Azalt: çizgi uzaması, küçülme yayı ve nişangâh kayması yok, yıldız ve çizgi 240 ms'de belirir.
- Kolaj: simge şeridin sağında, şerit renginde (emoji kendi renginde). Hareketi Azalt: açı, eğiklik ve vuruş yok, düz şerit.
- Odak: simge kelimenin sağında, kelimeyle birlikte küçülür ve solar (odakta vurgu renginde pop). Kelimesiz satırda (senkronsuz söz) Fisheye'ın sade kayan satırları. Hareketi Azalt: vuruş, yay ve hareket bulanıklığı yok, yalnız önceki iki kelime, yeni kelime 240 ms'de belirir; geride kalanların sabit bulanıklığı kalır.
- Satır geçişi: 320 ms, spring (response 0.45, damping 0.85).
- Enstrümantal: üç nokta, her biri 1.2 sn döngüde sırayla parlar.
- Tipografi: masaüstünde L = 44 pt, Sahne Modu'nda ekran yüksekliğinin %7'si. Satır aralığı 1.15. Maks. satır genişliği ekranın %70'i, uzun satırlar dengeli bölünür.
- Çeviri satırı: ana satırın %55 boyutu, ikincil renk, italik değil.

### 7.3 Cam kart
- 360×96 pt (kompakt), 420×132 pt (geniş). Köşe 22 pt.
- macOS 26: Liquid Glass, palet primary ile %12 renklendirme. 14–15: `hudWindow` materyali + 0.5 pt beyaz %20 kenar.
- İçerik: kapak (köşe 12 pt), başlık 15 pt semibold, sanatçı 13 pt, ince ilerleme çubuğu (vurgu rengi), kontroller.
- Kilit ekranında kontroller gösterilir ama etkileşim yalnızca kilit host'u destekliyorsa açılır; aksi halde salt bilgi.

### 7.4 Sahne Modu
- Arka plan: kapaktan türetilmiş, ağır bulanık (radius 80) ve karartılmış (%70) tam ekran zemin; 30 sn'de bir çok yavaş yakınlaşma (Ken Burns, ölçek 1.0→1.04).
- Işık çerçevesi + büyük sözler (Fisheye veya sahnenin stili) + alt orta kart.
- Kapanış ipucu: açılıştan 1,5 sn sonra 4 sn süreyle alt ortada "Çıkmak için herhangi bir tuşa bas". 15 pt, %90 beyaz, %55 siyah kapsül üstünde. İlk açılıştaki "kilit değildir" bilgisi de aynı yerde, 7 sn.
  - Önceden alt köşede 11 pt ve %50 opaktı; kullanıcı fark edilmediğini söyledi (2026-12-13).

## 8. Hareket (motion) sistemi

| Token | Değer |
|---|---|
| `motion.fast` | 120 ms ease-out |
| `motion.base` | 240 ms ease-in-out |
| `motion.slow` | 480 ms ease-in-out |
| `motion.palette` | 800 ms OKLab interpolasyon |
| `motion.spring.line` | response 0.45, damping 0.85 |
| `motion.spring.pop` | response 0.3, damping 0.6 |

**Hareketi Azalt**: 3D, lens, sürüklenme, Ken Burns, nabız kapalı; yalnız opaklık ve renk geçişleri (240 ms). Işık "Sabit idle".

## 9. Renk ve kontrast

- Paletten üç rol: `lyric` (ana metin), `highlight` (aktif kelime, ilerleme), `secondary` (gelecek/ikincil metin).
- Metin her zaman koyu sahne zemini üzerinde (masaüstü hedefinde metin arkasında %35 karartılmış yumuşak gölge "scrim", yarıçap 40) — açık duvar kâğıtlarında okunabilirlik için.
- Kontrast: `lyric` ve `highlight` ≥ 4.5:1, `secondary` ≥ 3:1. Hesap, bağıl parlaklığı 0,05 olan koyu zemine göre yapılır; scrim ve sahne zemini metnin arkasında bu sınırın altında kalmalıdır (`trd.md` §4.3).
- Kontrastı Artır açıkken: scrim %60, ikincil metin `lyric` rengine yaklaşır, glow azalır.
- Siyah-beyaz kapaklar: palet monokrom gelirse sahnenin "nötr aksan" rengi (sıcak beyaz) kullanılır.

## 10. Erişilebilirlik ve güvenlik

- Işığa duyarlılık: saniyede en fazla 3 flaş (WCAG 2.3.1; bir flaş = iki zıt büyük parlaklık değişimi); doygun kırmızı renkte eşik yarıya iner. Sınırlayıcı ayarlardan kapatılabilir (onaylı); Hareketi Azalt her durumda ışığı sabitler.
- VoiceOver: tüm menü ve ayar kontrolleri etiketli; overlay pencereleri erişilebilirlik ağacından gizli (`accessibilityHidden`).
- Klavye: Ayarlar tamamen klavyeyle gezilebilir.
- Dinamik tür: Ayarlar ve menü sistem metin boyutunu izler.
- Uygulama (M7-T7):
  - Hareketi Azalt: enstrümantal noktalar sabit, simge pop'u yok (doğrudan son boyut), rehber demosunda nabız ve akış yok. Işık, lens, Ship eğimi ve Ken Burns zaten öyleydi.
  - Kontrastı Artır: söz scrim'i %60, ikincil metin söz rengiyle yarı yarıya karışır, ışığın parıltısı yarıya iner. Sistem ayarı değişince hemen uygulanır.
  - Masaüstü söz katmanı erişilebilirlik ağacından gizli.
  - Etiketler: senkron kaydırıcısı adı ve değeri, kısayol kaydedicileri eylem adı ve değeri. Ayarlar ve rehberdeki sahne kartları klavyeyle gezilebilen düğmeler oldu.

## 11. Boş ve hata durumları (kullanıcı metni)

| Durum | Metin |
|---|---|
| Hiçbir şey çalmıyor | "Spotify veya Müzik'te bir şarkı aç." |
| Söz bulunamadı | "Bu şarkının sözlerini bulamadık. Işık seninle." + "Söz dosyası ekle" |
| Ses izni yok | "Işık şimdilik sözlerin ritmini izliyor." + "Sistem sesini aç" |
| Otomasyon izni yok | "Çalan şarkıyı görebilmem için izin gerekiyor." + "İzni aç" |
| Kilit katmanı desteklenmiyor | "Bu macOS sürümünde kilit ekranında gösteremiyoruz. Sahne Modu tam ekran aynı deneyimi sunar." |

## 12. Teslim edilecek tasarım dosyaları

1. Menü paneli (normal, çalıyor, uyarı).
2. Onboarding 4 ekran.
3. Ayarlar 7 sekme.
4. 4 söz stili × (masaüstü, Sahne Modu) mockup + hareket prototipi.
5. Işık çerçevesi: dahili ekran, harici ekran, ince/kalın/glow varyasyonları.
6. Cam kart: macOS 26 ve 14–15 varyantı.
7. Uygulama ikonu (1024 pt) ve menü ikonu şablonu.

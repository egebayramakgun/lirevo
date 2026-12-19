# M7S — Ek söz stilleri: elle test kontrol listeleri

## M7S-T1 — Kelime çizimi + Odak stili

Otomatik (`swift test --package-path LirevoKit`):
- `FocusStackTests`: yığın derinliği, solma, satır geçişi, Hareketi Azalt, yana dağılımın kararlılığı, derinliğin sıçramaması.
- `FocusSnapshotTests`: yerleşmiş yığın, vuruş anı, satır geçişi, Hareketi Azalt ve simgeler (`Snapshots/focus-*.png`); senkronsuz sözde boş kalmama; Sahne boyutunda GPU medyanı < 2 ms.
- Uygulama: `IntentTests` (Kestirmeler stil listesi tüm stilleri içeriyor), `ShortcutTests.cycles` (Odak'tan sonra Ship).

Elle (kullanıcı). Spotify ya da Müzik'te kelime zamanlı sözü olan bir şarkı çal.
1. Menü panelinde stil seçici tek sırada "Ship · Fisheye · Visual · Odak" gösteriyor mu? Panel kaymıyor mu? Odak'ı seç.
2. Odaktaki kelime büyük ve vurgu renginde mi? Önceki en çok 3 kelime yukarıda, küçülerek, solarak ve bulanıklaşarak sağa sola dağılıyor mu? Bir önceki kelime rahat okunuyor mu?
3. Her yeni kelime kısa bir vuruşla (hafif büyükten oturarak) geliyor mu? Hızlı kelimelerde takılma, sıçrama ya da üst üste binme göze batıyor mu?
4. Yeni satır başlayınca önceki satırın kelimeleri yukarı çıkıp sönüyor mu, yeni satırın ilk kelimesi tek başına mı geliyor?
5. Yalnız satır zamanlı bir şarkıda (kelimeler tahmini) geçişler daha yumuşak mı, okunur mu?
6. Ayarlar > Sözler'de "Kelime simgeleri" açıkken simge, eşleşen kelimenin sağında görünüp kelimeyle birlikte küçülüyor mu?
7. Sistem Ayarları > Erişilebilirlik > Ekran > Hareketi Azalt açıkken: vuruş ve kayma yok, yalnız önceki iki kelime, yeni kelime yumuşakça beliriyor mu?
8. Ayarlar > Sözler'de konumu (orta, alt, alt köşeler) ve boyutu (S–XL) değiştir: üstteki kelimeler ya da büyük kelime pencereden kesiliyor mu?
9. Sahne Modu'nda (⌃⌥⌘S) Odak: büyük ekranda düzen dengeli mi?
10. ⌃⌥⌘L stilleri sırayla dolaşıyor ve Odak'tan sonra Ship'e geçiyor mu? Kestirmeler'de "Söz Stilini Değiştir" eyleminin listesinde Odak var mı?
11. Uzun enstrümantal arada üç nokta çıkıyor mu?
12. (İsteğe bağlı) Etkinlik Monitörü'nde Lirevo'nun CPU'su Odak'ta Fisheye'dan belirgin yüksek mi?

Bir sorun varsa log: `log stream --level debug --predicate 'subsystem BEGINSWITH "app.lirevo"'`

### Sonuçlar

Kullanıcı, 2026-12-18: ✅ 1–12 sorunsuz ("All good").

## M7S-T2 — Kolaj stili

Otomatik (`swift test --package-path LirevoKit`):
- `CollageTests`: 3 kelimelik yığın, bulanıklık yok, yapıştırma vuruşu, açı (±2–6°) ve eğikliğin kelimeden türemesi, şerit üstü yazı kontrastı (≥ 4,5:1, koyu vurgu dahil), en az kalın yazı.
- `CollageSnapshotTests`: yerleşmiş, yapıştırma anı, Hareketi Azalt, monokrom kapak, simgeler (`Snapshots/collage-*.png`); Sahne boyutunda GPU medyanı < 2 ms.

Elle (kullanıcı). Kelime zamanlı sözü olan bir şarkı çal.
1. Stil seçici iki sıra mı (Ship · Fisheye · Visual / Odak · Kolaj), panel kaymıyor mu? Kolaj'ı seç.
2. Odaktaki kelime eğik, pastel bir kâğıt şeridin içinde, koyu yazıyla mı? Şeridin kenarları kesilmiş kâğıt gibi (hafif yamuk, tırtıklı) ve altında gölge var mı?
3. Yeni kelime "yapıştırılır" gibi (kısa büyüme) geliyor mu? Önceki kelimenin şeridi hızla sönüp kelime çıplak yukarı çıkıyor mu? En çok 3 kelime mi görünüyor?
4. Farklı kapaklarda (renkli, koyu, siyah-beyaz) şerit rengi ve yazı okunur mu? Göze batan bir renk oldu mu?
5. Kelime simgeleri açıkken simge şeridin sağında mı?
6. Hareketi Azalt açıkken şerit ve kelimeler düz (eğiksiz), yeni kelime yumuşakça mı beliriyor?
7. Konum (orta, alt, köşeler) ve boyut (S–XL) değişince bir şey pencereden kesiliyor mu?
8. Sahne Modu'nda Kolaj dengeli mi?
9. ⌃⌥⌘L Odak → Kolaj → Ship sırasıyla dolaşıyor mu? Kestirmeler'deki "Söz Stilini Değiştir" listesinde Kolaj var mı?

### Sonuçlar

Kullanıcı, 2026-12-18: ✅ 1–9 sorunsuz ("All good").

## M7S-T3 — Takımyıldız stili

Otomatik (`swift test --package-path LirevoKit`):
- `ConstellationTests`: kümeler (18 düğüm, satır bölünmez, uzun arada yeni küme), yerleşim (alan içinde, kararlı, etiketler çakışmıyor, ardışık yıldızlar arası görünür çizgi; 4–18 düğüm), kare durumu (aktif/etiket/çapa boyu, önceki satırlar daha soluk, çizgi uzaması, nişangâh kayması), önceki kümenin sönmesi, Hareketi Azalt.
- `ConstellationSnapshotTests`: yerleşmiş, geçiş, dolu küme (13 kelime), uzun satır, Sahne boyutu, Hareketi Azalt, simgeler (`Snapshots/constellation-*.png`); Sahne boyutunda GPU medyanı < 2 ms.

İlk sürüm (soldan sağa dalga) kullanıcının istediği görünüm değildi (2026-12-19, kullanıcının kendi tasarım görselleri): serbest yıldız haritası olarak yeniden yazıldı. Ardından işaretçi görsellerdeki gibi çember + uzun ışınlı yıldız oldu (artı çizgileri kalktı), etiketler yıldızın sağ altına alındı ve takımyıldız görüntüsü için ek (soluk) bağlantılar eklendi. Kullanıcı bildirimi: işaretçinin çevresinde hafif bir kare görünüyordu (hale dörtgen kenarında kesiliyordu) → düzeltildi; diğer düğümlerde de küçük yıldızlar istendi → eklendi.

Elle (kullanıcı). Kelime zamanlı sözü olan bir şarkı çal; Takımyıldız'ı seç.
1. Kelimeler alana dağılmış yıldızlar olarak, altlarında küçük etiketle mi beliriyor? Ardışık yıldızlar ince çizgilerle bağlanıyor mu?
2. Ağ birkaç satır boyunca büyüyüp sonra sönerek yeni bir ağ başlıyor mu?
3. Aktif kelime büyük ve işaretçinin (çember + yıldız) sağ altında mı? İşaretçi öncekinden yeni yıldıza kayıyor mu?
3a. Bazı yıldızlar ardışık olmayan yıldızlara soluk çizgilerle bağlanıp üçgenler/şekiller oluşturuyor mu? Okuma sırası yine takip edilebiliyor mu?
4. Görünüm istediğin gibi mi (etiket boyu, çizgi kalınlığı/soluk oluşu, ağın yoğunluğu)? Değiştirmek istediğin oran var mı?
5. Etiketler ve büyük kelime birbirinin üstüne biniyor mu?
6. Satır sonu kelimeleri biraz daha büyük kalıyor mu?
7. Hareketi Azalt açıkken kayma ve uzama olmadan, yalnız belirerek mi çalışıyor?
8. Masaüstünde konum ve boyut (S–XL) değişince bir şey pencereden kesiliyor mu? Sahne Modu'nda ağ ekrana yayılıyor mu?
9. ⌃⌥⌘L Kolaj → Takımyıldız → Ship sırasıyla dolaşıyor mu? Kestirmeler'deki "Söz Stilini Değiştir" listesinde Takımyıldız var mı?

### Sonuçlar

Kullanıcı, 2026-12-19: ✅ görünüm istenen gibi ("Yes, looks right"), yıldız haritası + çember/yıldız işaretçisi + ek bağlantılar + küçük düğüm yıldızlarıyla. M7S tamamlandı: 6 stil.

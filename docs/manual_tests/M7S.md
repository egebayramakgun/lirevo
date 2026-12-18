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

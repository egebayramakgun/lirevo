#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Bir spike'ı derleyip izin isteyebilen küçük bir .app paketine sarar ve imzalar.
# macOS izinleri (Otomasyon, sistem sesi) uygulamanın Info.plist açıklamasına ve imzasına
# bağlıdır; bu yüzden spike'lar Terminal'den çıplak ikili olarak değil .app olarak çalıştırılır.
#
# Kullanım: Spikes/bundle.sh S1AudioTap | S2NowPlaying | S4Capture | S5LockScreen | S6Fisheye
set -euo pipefail

name="${1:?Kullanım: $0 <S1AudioTap|S2NowPlaying|S4Capture|S5LockScreen|S6Fisheye|NowPlayingProbe>}"
cd "$(dirname "$0")"

swift build -c release --product "$name"
bin="$(swift build -c release --show-bin-path)/$name"

app="build/$name.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$bin" "$app/Contents/MacOS/$name"

# Shader'lar: Sources/<ad>/Shaders/*.metal → Contents/Resources/default.metallib (Metal Toolchain gerekir:
# xcodebuild -downloadComponent MetalToolchain)
shaders=(Sources/"$name"/Shaders/*.metal)
if [ -e "${shaders[0]}" ]; then
  mkdir -p "$app/Contents/Resources" build/air
  airs=()
  for f in "${shaders[@]}"; do
    air="build/air/$(basename "${f%.metal}").air"
    xcrun -sdk macosx metal -c -fno-fast-math "$f" -o "$air"
    airs+=("$air")
  done
  xcrun -sdk macosx metallib "${airs[@]}" -o "$app/Contents/Resources/default.metallib"
fi

lower="$(echo "$name" | tr '[:upper:]' '[:lower:]')"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>app.lirevo.spikes.$lower</string>
  <key>CFBundleName</key><string>$name</string>
  <key>CFBundleExecutable</key><string>$name</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.2</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppleEventsUsageDescription</key>
  <string>Bu araç, Spotify ve Müzik'te çalan parçanın konumunu ölçmek için izin ister.</string>
  <key>NSAudioCaptureUsageDescription</key>
  <string>Bu spike, sistem sesi yakalamanın çalıştığını ölçmek için izin ister. Ses kaydedilmez.</string>
</dict>
</plist>
PLIST

# İmza: varsa Apple Development kimliği (izinler derlemeler arasında korunur), yoksa ad-hoc.
identity="$(security find-identity -v -p codesigning 2>/dev/null | grep -m1 'Apple Development' | sed -E 's/.*"(.*)"/\1/' || true)"
codesign --force --sign "${identity:--}" "$app" >/dev/null
echo "Hazır: Spikes/$app (imza: ${identity:-ad-hoc})"

#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Yayından önce: site/capabilities.json imzası, uygulamaya gömülen açık anahtarla doğrulanır (OpenSSL 3).
# Yanlış imzalı dosya uygulamalarda sessizce reddedilirdi; burada yayın durur.
# Kullanım: Tools/Capabilities/verify_site.sh [json] [xcconfig]
set -euo pipefail
cd "$(dirname "$0")/../.."
JSON="${1:-site/capabilities.json}"
CONFIG="${2:-Config/App.xcconfig}"
KEY=$(sed -n 's/^APP_CAPABILITIES_PUBLIC_KEY *= *//p' "$CONFIG" | sed 's/\$()//g' | tr -d '[:space:]')
if [ -z "$KEY" ]; then
  echo "Açık anahtar henüz ayarlı değil; imza denetlenmedi."
  exit 0
fi
[ -f "$JSON.sig" ] || { echo "Hata: $JSON.sig yok (önce imzala)" >&2; exit 1; }
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
# Ham 32 baytlık Ed25519 anahtarı → SubjectPublicKeyInfo (DER).
{ printf '\x30\x2a\x30\x05\x06\x03\x2b\x65\x70\x03\x21\x00'; printf '%s' "$KEY" | openssl base64 -d -A; } > "$WORK/key.der"
tr -d '[:space:]' < "$JSON.sig" | openssl base64 -d -A > "$WORK/sig"
openssl pkeyutl -verify -pubin -keyform DER -inkey "$WORK/key.der" -rawin -in "$JSON" -sigfile "$WORK/sig"

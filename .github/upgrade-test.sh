#!/usr/bin/env bash
# Güncelleme testi (29 Kasım 2026): önceki yayının APK'ları emülatöre kurulur, yeni APK her birinin
# üstüne güncelleme olarak kurulmalı (veri silinmeden). Sürüm kodu eskisinden küçükse ya da imza
# tutmazsa Android kurmaz; bu durumda yayın durur. Çağıran: build-apk.yml emülatör adımı.
# Kullanım: upgrade-test.sh <yeni.apk>   Ortam: GH_TOKEN, GITHUB_REPOSITORY, KANAL, APP_VERSION
set -euo pipefail
NEW=${1:?yeni APK yolu}
if [ "${KANAL:-}" = demo ]; then major=11; else major=1; fi
CUR="v${APP_VERSION:?}"

# Bu kanalın en yeni yayını (yeni sürümün kendisi hariç)
PREV=$(gh release list -R "$GITHUB_REPOSITORY" --limit 50 --json tagName \
  -q "[.[].tagName | select(test(\"^v${major}\\\\.[0-9]+\$\")) | select(. != \"$CUR\")][0] // \"\"")
if [ -z "$PREV" ]; then
  echo "::warning::Güncelleme testi: önceki yayın yok, atlandı"
  exit 0
fi

D=$(mktemp -d)
gh release download "$PREV" -R "$GITHUB_REPOSITORY" -p '*.apk' -D "$D"
AAPT=$(ls -d "$ANDROID_HOME"/build-tools/*/aapt2 | sort -V | tail -1)
PKG=$("$AAPT" dump packagename "$NEW")
n=0
for OLD in "$D"/*.apk; do
  # Emülatör x86_64: yalnız ARM'a özel eski APK'lar burada kurulamaz, atlanır
  case "$(basename "$OLD")" in *arm64*|*armeabi*) continue ;; esac
  [ "$("$AAPT" dump packagename "$OLD")" = "$PKG" ] || continue
  adb uninstall "$PKG" >/dev/null 2>&1 || true
  out=$(adb install "$OLD" 2>&1 || true)
  echo "$out" | grep -q Success || { echo "::error::Güncelleme testi: eski APK kurulamadı ($PREV $(basename "$OLD")): $out"; exit 1; }
  out=$(adb install -r "$NEW" 2>&1 || true)
  echo "$out" | grep -q Success || { echo "::error::Güncelleme testi: yeni APK, $PREV $(basename "$OLD") üstüne kurulamadı: $out"; exit 1; }
  echo "Güncelleme testi: $PREV $(basename "$OLD") → $CUR ✓"
  n=$((n + 1))
done
adb uninstall "$PKG" >/dev/null 2>&1 || true
[ "$n" -gt 0 ] || { echo "::error::Güncelleme testi: $PREV yayınında denenecek APK yok"; exit 1; }

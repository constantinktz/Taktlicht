#!/bin/bash
# Baut build/HueMusik.app und signiert sie.
#   --install   kopiert die App nach ~/Applications (öffnet sie nicht)
# Umgebungsvariablen:
#   HUEMUSIK_SCRATCH  anderer Bauordner (Standard .build)
#   HUEMUSIK_SIGN     bestimmtes Signier-Zertifikat, "-" für ad hoc
set -euo pipefail

fail() { echo "Fehler: $*" >&2; exit 1; }

REPO="$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO"
INSTALL=0
for a in "$@"; do
  case "$a" in
    --install) INSTALL=1 ;;
    -h|--help) sed -n '2,6p' "$REPO/scripts/build-app.sh"; exit 0 ;;
    *) echo "Unbekannte Option: $a" >&2; exit 2 ;;
  esac
done

SCRATCH="${HUEMUSIK_SCRATCH:-.build}"
APP="$REPO/build/HueMusik.app"
ICON="$REPO/build/AppIcon.icns"
DEST="$HOME/Applications/HueMusik.app"
VERSION="$(tr -d '[:space:]' < "$REPO/VERSION")"
[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] || fail "In VERSION steht keine gültige Nummer wie 1.2.3: '$VERSION'"
xcode-select -p >/dev/null 2>&1 || fail "Swift fehlt. Bitte erst Xcode oder die Command Line Tools installieren: xcode-select --install"

check_not_running() {
  # Fester Vergleich statt Muster, damit Sonderzeichen im Pfad nicht stören
  if ps -axww -o comm= | grep -Fx "$DEST/Contents/MacOS/HueMusik" >/dev/null; then
    fail "HueMusik läuft noch. Bitte beenden und noch einmal installieren."
  fi
}
[ "$INSTALL" = 0 ] || check_not_running

mkdir -p "$REPO/build"
# Alles entsteht erst in Zwischenordnern. Bei einem Fehler bleibt die alte App, wie sie war.
STAGE="$(mktemp -d "$REPO/build/.neu.XXXXXX")"
NEXT=""; OLD=""
cleanup() {
  rm -rf "$STAGE"
  [ -z "$NEXT" ] || rm -rf "$NEXT"
  if [ -n "$OLD" ] && [ -e "$OLD" ]; then
    if [ -e "$DEST" ]; then rm -rf "$OLD"; else mv "$OLD" "$DEST"; fi
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

# Den Command Line Tools fehlt ab SDK 27 ein Baustein für SwiftUI (@State), den nur Xcode mitbringt.
# Sie liefern aber ältere SDKs mit. Dann nehmen wir das neueste, mit dem es geht.
if [[ "$(xcode-select -p)" == */CommandLineTools* ]] && [ -z "${SDKROOT:-}" ]; then
  printf 'import SwiftUI\nstruct V: View { @State var x = 0; var body: some View { Text("\\(x)") } }\n' > "$STAGE/probe.swift"
  probe() { swiftc -typecheck "$@" "$STAGE/probe.swift" >/dev/null 2>&1; }
  if ! probe; then
    while IFS= read -r sdk; do
      if probe -sdk "$sdk"; then export SDKROOT="$sdk"; break; fi
    done < <(ls -d "$(xcode-select -p)"/SDKs/MacOSX[0-9]*.sdk 2>/dev/null | sort -Vr)
    [ -n "${SDKROOT:-}" ] || fail "Die Command Line Tools reichen hier nicht. Bitte Xcode installieren und mit 'sudo xcode-select -s /Applications/Xcode.app' auswählen."
    echo "Nehme $(basename "$SDKROOT"), das aktuelle SDK braucht Xcode."
  fi
fi

echo "Baue HueMusik …"
swift build -c release --product HueMusikApp --scratch-path "$SCRATCH"
BIN="$(swift build -c release --product HueMusikApp --scratch-path "$SCRATCH" --show-bin-path)/HueMusikApp"

if [ ! -f "$ICON" ] || [ "$REPO/scripts/make-icon.swift" -nt "$ICON" ]; then
  echo "Zeichne Icon …"
  swift "$REPO/scripts/make-icon.swift" "$STAGE/AppIcon.iconset"
  iconutil -c icns "$STAGE/AppIcon.iconset" -o "$STAGE/AppIcon.icns"
  mv -f "$STAGE/AppIcon.icns" "$ICON"
fi

NEW="$STAGE/HueMusik.app"
mkdir -p "$NEW/Contents/MacOS" "$NEW/Contents/Resources"
cp "$BIN" "$NEW/Contents/MacOS/HueMusik"
cp "$ICON" "$NEW/Contents/Resources/AppIcon.icns"
# Nur das eigene Repo zählt, nicht eines, in dem ein ZIP ohne .git zufällig liegt
BUILD=""
[ ! -e "$REPO/.git" ] || BUILD="$(git rev-list --count HEAD 2>/dev/null || true)"
[[ "$BUILD" =~ ^[0-9]+$ ]] || BUILD=1
cat > "$NEW/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>de.kautz.huemusik</string>
  <key>CFBundleName</key><string>HueMusik</string>
  <key>CFBundleDisplayName</key><string>HueMusik</string>
  <key>CFBundleExecutable</key><string>HueMusik</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleDevelopmentRegion</key><string>de</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>14.4</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAudioCaptureUsageDescription</key><string>HueMusik hört den Ton deines Macs mit, damit die Lampen zur Musik passen. Der Ton wird nicht aufgezeichnet und verlässt den Mac nicht.</string>
  <key>NSLocalNetworkUsageDescription</key><string>HueMusik spricht mit deiner Hue Bridge im Heimnetz.</string>
  <key>NSBonjourServices</key><array><string>_hue._tcp</string></array>
  <key>NSAppleEventsUsageDescription</key><string>HueMusik liest Titel und Cover aus deinem Musikprogramm, um die Farben anzupassen.</string>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict>
</plist>
PLIST
plutil -lint -s "$NEW/Contents/Info.plist"

# Immer dasselbe Zertifikat nehmen, sonst fragt macOS nach jedem Neubau wieder nach den Freigaben.
SIGN="${HUEMUSIK_SIGN:-$(security find-identity -v -p codesigning | grep 'Apple Development' | sort -k3 | awk 'NR==1{print $2}' || true)}"
# Ohne Hardened Runtime: Die braucht nur, wer notarisiert. Sie würde für Apple Music eine eigene Berechtigung
# (com.apple.security.automation.apple-events) verlangen, sonst blockiert macOS das Cover.
sign() { perl -e 'alarm 90; exec @ARGV' codesign --force --timestamp=none -s "$1" "$NEW"; }
xattr -cr "$NEW" # Finder- und iCloud-Anhängsel lässt codesign nicht zu
if [ -n "$SIGN" ] && [ "$SIGN" != "-" ]; then
  # Nicht still ad hoc weitermachen: Das würde beim Installieren die Freigaben kosten
  sign "$SIGN" || fail "Signieren mit '$SIGN' ging nicht. Schlüsselbund entsperren oder mit HUEMUSIK_SIGN=- ad hoc bauen."
  echo "Signiert mit Entwickler-Zertifikat."
else
  sign - || fail "Ad-hoc-Signieren ging nicht."
  echo "Ad hoc signiert. Nach jedem Neubau fragt macOS die Freigaben neu ab." >&2
fi
codesign --verify --strict "$NEW"
rm -rf "$APP"
mv "$NEW" "$APP"
echo "Gebaut: $APP"

if [ "$INSTALL" = 1 ]; then
  mkdir -p "$HOME/Applications"
  NEXT="$HOME/Applications/.HueMusik.neu.$$"
  ditto "$APP" "$NEXT"
  codesign --verify --strict "$NEXT"
  check_not_running
  if [ -e "$DEST" ]; then
    OLD="$HOME/Applications/.HueMusik.alt.$$"
    mv "$DEST" "$OLD"
  fi
  mv "$NEXT" "$DEST" # scheitert das, holt cleanup die alte App zurück
  echo "Installiert: $DEST"
fi

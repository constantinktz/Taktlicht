#!/bin/bash
# Baut ein fertiges Release lokal: releases/vX.Y.Z/ mit DMG, Prüfsumme und Versionstext.
# Nummer aus VERSION, Text aus CHANGELOG.md. Lädt nichts hoch und setzt keinen Tag.
set -euo pipefail

fail() { echo "Fehler: $*" >&2; exit 1; }

REPO="$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO"
case "${1:-}" in
  "") ;;
  -h|--help) sed -n '2,3p' scripts/release.sh; exit 0 ;;
  *) echo "Unbekannte Option: $1" >&2; exit 2 ;;
esac

VERSION="$(tr -d '[:space:]' < VERSION)"
OUT="releases/v$VERSION"
DMG="Taktlicht-$VERSION.dmg"
[ -z "$(git status --porcelain)" ] || fail "Es gibt Änderungen ohne Commit. Ein Release muss genau einem Commit entsprechen."
[ ! -e "$OUT" ] || fail "$OUT gibt es schon. Nummer in VERSION erhöhen oder den Ordner selbst entfernen."
NOTES="$(awk -v v="$VERSION" '/^## /{on=($2==v); next} on' CHANGELOG.md)"
[ -n "${NOTES//[[:space:]]/}" ] || fail "In CHANGELOG.md fehlt der Abschnitt '## $VERSION'."

echo "Teste …"
./scripts/test.sh

# Ad hoc statt mit "Apple Development": Das Zertifikat hilft auf fremden Macs nicht
# und würde Name oder Mailadresse des Entwicklers in jede Kopie schreiben.
TAKTLICHT_SIGN=- TAKTLICHT_UNIVERSAL=1 ./scripts/build-app.sh

mkdir -p releases
STAGE="$(mktemp -d "$REPO/releases/.neu.XXXXXX")"
MOUNT=""
cleanup() {
  [ -z "$MOUNT" ] || hdiutil detach "$MOUNT" -quiet || true
  rm -rf "$STAGE"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

echo "Packe $DMG …"
mkdir "$STAGE/inhalt" "$STAGE/fertig" "$STAGE/mount"
ditto build/Taktlicht.app "$STAGE/inhalt/Taktlicht.app"
ln -s /Applications "$STAGE/inhalt/Programme"
hdiutil create -quiet -volname "Taktlicht $VERSION" -srcfolder "$STAGE/inhalt" -fs HFS+ -format UDZO "$STAGE/fertig/$DMG"

# Prüfen, was wirklich im DMG liegt, nicht das, was hineinsollte
hdiutil attach "$STAGE/fertig/$DMG" -quiet -nobrowse -readonly -mountpoint "$STAGE/mount"
MOUNT="$STAGE/mount"
APP="$MOUNT/Taktlicht.app"
codesign --verify --deep --strict "$APP"
ARCHS=" $(lipo -archs "$APP/Contents/MacOS/Taktlicht") "
[[ "$ARCHS" == *" arm64 "* && "$ARCHS" == *" x86_64 "* ]] || fail "Im DMG fehlt eine Architektur."
[ "$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")" = "$VERSION" ] || fail "Im DMG steckt eine andere Version."
hdiutil detach "$MOUNT" -quiet
MOUNT=""

(cd "$STAGE/fertig" && shasum -a 256 "$DMG" > "$DMG.sha256")
printf '%s\n' "$NOTES" | sed '/./,$!d' > "$STAGE/fertig/NOTES.md"
mv "$STAGE/fertig" "$OUT"

echo "Fertig: $OUT"
echo "Auf GitHub veröffentlichen, wenn du willst:"
echo "  git tag v$VERSION && git push origin main v$VERSION"
echo "  gh release create v$VERSION $OUT/$DMG $OUT/$DMG.sha256 --verify-tag --title 'Taktlicht $VERSION' --notes-file $OUT/NOTES.md"

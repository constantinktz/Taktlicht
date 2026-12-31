# Entwickeln

Zum Bauen reichen Xcode oder die Command Line Tools mit Swift 6. Für Tests und Releases braucht es Xcode. Externe Pakete gibt es nicht.

## Bauen und installieren

```bash
./scripts/build-app.sh             # baut build/Taktlicht.app
./scripts/build-app.sh --install   # kopiert sie dazu nach ~/Applications
```

Läuft Taktlicht gerade, bricht `--install` ab. Dann erst die App beenden. Scheitert die Installation, bleibt die alte App erhalten.

Das Skript signiert mit dem ersten Zertifikat „Apple Development“ aus dem Schlüsselbund. Ohne Zertifikat signiert es ad hoc, dann fragt macOS nach jedem Neubau wieder nach den Freigaben. Mit `TAKTLICHT_SIGN` lässt sich ein bestimmtes Zertifikat wählen.

## Testen

```bash
./scripts/test.sh                  # alle Tests, optimiert und parallel
./scripts/test.sh HueLinkTests     # nur ein Teil
```

`swift test` geht auch, dauert aber rund dreimal so lange.

Die Tests laufen gegen eine nachgestellte Bridge auf `127.0.0.1` und brauchen `openssl` (`brew install openssl`). Ohne `openssl` werden die Verschlüsselungstests übersprungen. **Nie gegen die echte Bridge testen.**

Die Regeln zum Schutz fremder Lampen stehen in `LampGuard.swift` und `LockedNames.swift` unter `Sources/HueLink`. Sie dürfen nicht gelockert werden.

## Aufbau

| Ordner | Inhalt |
| --- | --- |
| `Sources/LightModel` | Gemeinsame Datentypen, Farben, Einstellungen |
| `Sources/LightCore` | Musikanalyse und Lichtregie, ohne Ein- und Ausgabe am Gerät |
| `Sources/HueLink` | Bridge finden, koppeln, Lichtstrom, Lampensperre |
| `Sources/SystemAudio` | Systemton, laufendes Lied, Coverfarben |
| `Sources/TaktlichtApp` | Oberfläche (SwiftUI) |
| `Sources/taktlicht` | Kommandozeile zum Auswerten von Audiodateien |

## Werkzeuge

Bilder für die README rendern, ohne Ton und Bridge:

```bash
swift build
.build/debug/TaktlichtApp --snapshot docs/haupt.png --view haupt
.build/debug/TaktlichtApp --snapshot docs/lampen.png --view lampen
.build/debug/TaktlichtApp --snapshot docs/abgleich.png --view abgleich
```

Analyse einer Audiodatei ansehen:

```bash
swift run -c release taktlicht lied.wav
```

Takterkennung gegen eine Referenz messen (Python mit `beat_this`, `soundfile` und `numpy`):

```bash
python3 scripts/eval/referenz.py ordner/
python3 scripts/eval/vergleich.py .build/release/taktlicht ordner/
```

## Neue Version

1. Nummer in `VERSION` erhöhen und in `CHANGELOG.md` einen Abschnitt `## x.y.z` schreiben.
2. Committen. Die Build-Nummer kommt aus der Anzahl der Commits.
3. `./scripts/release.sh`

Das Skript testet, baut für Apple-Chip und Intel und legt DMG, Prüfsumme und Versionstext unter `releases/vx.y.z/` ab. Hochgeladen wird nichts, die Befehle für GitHub zeigt es am Ende.

Releases sind ad hoc signiert und nicht notarisiert. Dafür bräuchte es ein bezahltes Apple-Entwicklerkonto mit einem Zertifikat „Developer ID“.

Eine CI gibt es absichtlich nicht, Tests, Bau und Releases laufen lokal.

# HueMusik

Mac-App, die Philips-Hue-Lampen live zur Musik steuert. Das Licht zeigt Takt, Aufbau, Drops, Stimme und Stimmung, nicht nur die Lautstärke. Gebaut vor allem für Techno.

![Hauptfenster](docs/haupt.png)

> **Achtung, Lichtblitze:** Strobe, Aufbau und Drops lassen die Lampen öfter als dreimal pro Sekunde blitzen, auch ohne dass jemand einen Knopf drückt. Das kann bei lichtempfindlichen Menschen epileptische Anfälle auslösen.

## Was sie kann

- Hört den Systemton des Macs mit, egal aus welcher App. Das Mikrofon bleibt zu.
- Erkennt Tempo, Taktschlag, Kick, Snare, Hi-Hat, Aufbau, Drop, Tonart und Gesang.
- Vier Stile (Techno, Puls, Fluss, Club) und eine Automatik, die passend auswählt.
- Farben aus Stimmung, Albumcover oder festen Paletten, auch nur Weiß.
- Merkt sich gehörte Lieder und kennt den nächsten Drop schon vorher.
- Gleicht die Verzögerung von AirPods und Lautsprechern aus und merkt sich den Wert je Ausgabegerät.
- Verbindet sich nach einem kurzen WLAN-Aussetzer bis zu dreimal von selbst neu.

## Voraussetzungen

- macOS 14.4 oder neuer
- Xcode oder die Command Line Tools mit Swift 6
- Hue Bridge mit einem Entertainment-Bereich, angelegt in der Hue-App

Externe Pakete braucht das Projekt nicht.

## Bauen und installieren

```bash
./scripts/build-app.sh             # baut build/HueMusik.app
./scripts/build-app.sh --install   # kopiert sie dazu nach ~/Applications
```

Läuft HueMusik gerade, bricht `--install` ab. Dann erst die App beenden. Scheitert die Installation, bleibt die alte App erhalten.

Das Skript signiert mit dem ersten Zertifikat „Apple Development“ aus dem Schlüsselbund. Ohne Zertifikat signiert es ad hoc, dann fragt macOS nach jedem Neubau wieder nach den Freigaben. Mit `HUEMUSIK_SIGN` lässt sich ein bestimmtes Zertifikat wählen.

Die App ist nicht von Apple notarisiert. Auf einem anderen Mac baut man sie am besten dort selbst.

## Erster Start

1. App öffnen. Sie hört gleich zu, dafür den Zugriff auf den Systemton erlauben. Läuft Apple Music, fragt macOS auch, ob HueMusik es steuern darf. Damit liest sie Titel und Cover.
2. „Lampen einrichten“ öffnen, die Bridge suchen, das lokale Netzwerk erlauben und den Knopf auf der Bridge drücken.
3. Eintragen, wessen Lampen nie angehen dürfen, oder „Niemand“ wählen. Vorher bleibt alles gesperrt.
4. Den Entertainment-Bereich wählen und jede Lampe einzeln freigeben.
5. „Echte Lampen“ einschalten. Bis dahin läuft nur die Vorschau.
6. Bei Bedarf „Licht und Ton abgleichen“ öffnen, vor allem mit Bluetooth-Kopfhörern.

| Problem | Lösung |
| --- | --- |
| Die App hört nichts | Systemeinstellungen, Datenschutz & Sicherheit, Bildschirm- & Systemaudioaufnahme: HueMusik erlauben |
| Bridge nicht gefunden oder nicht erreichbar | Systemeinstellungen, Datenschutz & Sicherheit, Lokales Netzwerk: HueMusik erlauben |
| Mehrere Bridges im Netz | Die App nimmt immer die erste nach Namen, eine Auswahl gibt es noch nicht |
| „Eine andere App steuert das Licht“ | Hue Sync oder ähnliche Apps beenden, die Bridge erlaubt nur einen Lichtstrom |
| „Das Zertifikat der Bridge hat sich geändert“ | Nur nach Tausch oder Zurücksetzen der Bridge neu koppeln |

## Schutz fremder Lampen

An einer Bridge hängen oft auch Lampen anderer Leute. Deshalb gilt:

- Die App steuert nur einen Entertainment-Bereich, in dem jede einzelne Lampe freigegeben ist. Vor jedem Start liest sie den Bereich frisch von der Bridge und prüft ihn neu.
- Du trägst selbst ein, welche Namen gesperrt sind. Kommt ein solcher Name bei Lampe, Raum, Zone oder Bereich vor, lässt sich die Lampe nicht freigeben. Namen unter 6 Zeichen zählen nur am Wortanfang, damit sie nicht zu viel treffen. Trag auch Spitznamen und andere Schreibweisen ein.
- Lampen, die sich nicht zuordnen lassen, sind immer gesperrt.
- Räume, Gruppen, Szenen und einzelne Lampen schaltet sie nie.

Die Regeln stehen in `LampGuard.swift` und `LockedNames.swift` unter `Sources/HueLink`. Sie dürfen nicht gelockert werden.

## Daten und Netzwerk

- **Ton:** wird nur im Speicher ausgewertet und nicht aufgezeichnet.
- **Liedgedächtnis:** Fingerabdrücke und Lichtverläufe liegen in `~/Library/Application Support/HueMusik/Gedaechtnis`. Ton lässt sich daraus nicht abspielen. Zum Löschen die App beenden und den Ordner entfernen.
- **Bridge:** Der Schlüssel liegt im Schlüsselbund. Das Zertifikat wird beim Koppeln gemerkt und danach erzwungen.
- **Internet:** Nur für das Albumcover. Spielt etwas anderes als Apple Music, zum Beispiel Spotify oder ein Video im Browser, gehen Künstler und Titel an Apples öffentliche Musiksuche (`itunes.apple.com`). Das Bild kommt von der Adresse, die Apple dafür nennt.

## Entwickeln

Dafür braucht es Xcode, die Command Line Tools allein reichen nicht.

```bash
swift build
swift test
```

Die Tests laufen gegen eine nachgestellte Bridge auf `127.0.0.1` und brauchen `openssl` (`brew install openssl`). Ohne `openssl` werden die Verschlüsselungstests übersprungen. **Nie gegen die echte Bridge testen.**

| Ordner | Inhalt |
| --- | --- |
| `Sources/LightModel` | Gemeinsame Datentypen, Farben, Einstellungen |
| `Sources/LightCore` | Musikanalyse und Lichtregie, ohne Ein- und Ausgabe am Gerät |
| `Sources/HueLink` | Bridge finden, koppeln, Lichtstrom, Lampensperre |
| `Sources/SystemAudio` | Systemton, laufendes Lied, Coverfarben |
| `Sources/HueMusikApp` | Oberfläche (SwiftUI) |
| `Sources/huemusik` | Kommandozeile zum Auswerten von Audiodateien |

Oberfläche als Bild rendern, ohne Ton und Bridge:

```bash
.build/debug/HueMusikApp --snapshot docs/haupt.png --view haupt
```

Analyse einer Audiodatei ansehen:

```bash
swift run -c release huemusik lied.wav
```

Takterkennung gegen eine Referenz messen (Python mit `beat_this`, `soundfile` und `numpy`):

```bash
python3 scripts/eval/referenz.py ordner/
python3 scripts/eval/vergleich.py .build/release/huemusik ordner/
```

## Neue Version

1. Nummer in `VERSION` erhöhen. Die Build-Nummer kommt aus der Anzahl der Commits.
2. `swift test` laufen lassen.
3. Committen, taggen (`git tag v$(cat VERSION)`) und pushen.
4. `./scripts/build-app.sh --install`

Eine CI gibt es absichtlich nicht, Tests und Bau laufen lokal.

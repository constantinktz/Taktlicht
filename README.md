<div align="center">

<img src="docs/icon.png" width="128" alt="">

# Taktlicht

**Deine Philips-Hue-Lampen spielen mit. Live zu jeder Musik, die auf dem Mac läuft.**

Taktlicht erkennt Takt, Aufbau, Drops, Stimme und Stimmung und macht daraus Licht.<br>
Gebaut vor allem für Techno.

macOS 14.4 oder neuer · Apple-Chip und Intel · [MIT-Lizenz](LICENSE)

[Installieren](#installieren) · [Erster Start](#erster-start) · [Datenschutz](#daten-und-netzwerk) · [Entwickeln](docs/ENTWICKELN.md)

</div>

![Hauptfenster von Taktlicht mit Raumvorschau, Songverlauf und Live-Tasten](docs/haupt.png)

> [!WARNING]
> **Lichtblitze:** Strobe, Aufbau und Drops lassen die Lampen öfter als dreimal pro Sekunde blitzen, auch ohne dass jemand einen Knopf drückt. Das kann bei lichtempfindlichen Menschen epileptische Anfälle auslösen.

## Was sie kann

- **Hört alles mit:** Der Systemton des Macs reicht, egal aus welcher App. Das Mikrofon bleibt zu.
- **Versteht Musik:** Tempo, Taktschlag, Kick, Snare, Hi-Hat, Aufbau, Drop, Tonart und Gesang.
- **Wählt den Stil:** Techno, Puls, Fluss oder Club. Die Automatik nimmt, was gerade passt.
- **Findet die Farben:** aus Stimmung, Albumcover oder festen Paletten, auch nur Weiß.
- **Kennt den Drop:** Gehörte Lieder merkt sie sich und weiß beim nächsten Mal vorher, wann es losgeht.
- **Bleibt im Takt:** Die Verzögerung von AirPods und Lautsprechern gleicht sie aus und merkt sich den Wert je Gerät.
- **Lässt dich ran:** Aufbau, Drop, Strobe und Blackout liegen auf Tasten.

## Installieren

Du brauchst eine Hue Bridge mit einem Entertainment-Bereich, angelegt in der Hue-App.

1. `Taktlicht-x.y.z.dmg` unter [Releases](https://github.com/constantinktz/Taktlicht/releases) laden und öffnen.
2. Taktlicht in den Ordner „Programme“ ziehen und starten.
3. macOS blockiert den ersten Start, weil die App nicht von Apple notarisiert ist. Öffne die Systemeinstellungen, dann „Datenschutz & Sicherheit“, und klick unten auf „Dennoch öffnen“.

Nach einem Update von Taktlicht fragt macOS die Freigaben noch einmal ab.

Lieber selbst bauen? Mit Xcode reicht `./scripts/build-app.sh --install`. Mehr dazu unter [Entwickeln](docs/ENTWICKELN.md).

## Erster Start

1. App öffnen. Sie hört gleich zu, dafür den Zugriff auf den Systemton erlauben. Läuft Apple Music, fragt macOS auch, ob Taktlicht es steuern darf. Damit liest sie Titel und Cover.
2. „Lampen einrichten“ öffnen, die Bridge suchen, das lokale Netzwerk erlauben und den Knopf auf der Bridge drücken. Bei mehreren Bridges fragt die App, welche deine ist.
3. Eintragen, wessen Lampen nie angehen dürfen, oder „Niemand“ wählen. Vorher bleibt alles gesperrt.
4. Den Entertainment-Bereich wählen und jede Lampe einzeln freigeben.
5. „Echte Lampen“ einschalten. Bis dahin läuft nur die Vorschau.
6. Bei Bedarf „Licht und Ton abgleichen“ öffnen, vor allem mit Bluetooth-Kopfhörern.

<p align="center">
  <img src="docs/lampen.png" width="48%" alt="Lampen einrichten: Bereich wählen und jede Lampe einzeln freigeben">
  <img src="docs/abgleich.png" width="48%" alt="Licht und Ton abgleichen">
</p>

### Wenn etwas nicht klappt

| Problem | Lösung |
| --- | --- |
| Die App hört nichts | Systemeinstellungen, Datenschutz & Sicherheit, Bildschirm- & Systemaudioaufnahme: Taktlicht erlauben |
| Bridge nicht gefunden oder nicht erreichbar | Systemeinstellungen, Datenschutz & Sicherheit, Lokales Netzwerk: Taktlicht erlauben |
| „Eine andere App steuert das Licht“ | Hue Sync oder ähnliche Apps beenden, die Bridge erlaubt nur einen Lichtstrom |
| „Das Zertifikat der Bridge hat sich geändert“ | Nur nach Tausch oder Zurücksetzen der Bridge neu koppeln |

## Schutz fremder Lampen

An einer Bridge hängen oft auch Lampen anderer Leute. Deshalb gilt:

- Die App steuert nur einen Entertainment-Bereich, in dem jede einzelne Lampe freigegeben ist. Vor jedem Start liest sie den Bereich frisch von der Bridge und prüft ihn neu.
- Du trägst selbst ein, welche Namen gesperrt sind. Kommt ein solcher Name bei Lampe, Raum oder Zone vor, lässt sich die Lampe nicht freigeben. Steht er im Namen des Bereichs, startet der ganze Bereich nicht. Namen unter 6 Zeichen zählen nur am Wortanfang, damit sie nicht zu viel treffen. Trag auch Spitznamen und andere Schreibweisen ein.
- Lampen, die sich nicht zuordnen lassen, sind immer gesperrt.
- Räume, Gruppen, Szenen und einzelne Lampen schaltet sie nie.

## Daten und Netzwerk

Kein Konto, keine Statistik, keine Werbung.

- **Ton:** wird nur im Speicher ausgewertet und nicht aufgezeichnet.
- **Liedgedächtnis:** Fingerabdrücke und Lichtverläufe liegen in `~/Library/Application Support/Taktlicht/Gedaechtnis`. Ton lässt sich daraus nicht abspielen. Zum Löschen die App beenden und den Ordner entfernen.
- **Bridge:** Der Schlüssel liegt im Schlüsselbund. Das Zertifikat wird beim Koppeln gemerkt und danach erzwungen.
- **Internet:** Nur für das Albumcover. Spielt etwas anderes als Apple Music, zum Beispiel Spotify oder ein Video im Browser, gehen Künstler und Titel an Apples öffentliche Musiksuche (`itunes.apple.com`). Das Bild kommt von der Adresse, die Apple dafür nennt.

Titel aus anderen Apps als Apple Music liest Taktlicht über eine interne Schnittstelle von macOS. Fällt sie mit einem Update weg, fehlen dort Titel und Coverfarben. Das Licht zur Musik läuft weiter.

## Lizenz

[MIT](LICENSE), © 2026 Constantin Kautz. Was sich je Version ändert, steht im [Changelog](CHANGELOG.md).

Taktlicht ist ein privates Projekt und steht in keiner Verbindung zu Signify oder Apple. Philips Hue ist eine Marke von Koninklijke Philips N.V., AirPods und Apple Music sind Marken von Apple Inc.

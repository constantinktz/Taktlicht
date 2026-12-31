# Changelog

## 1.0.0 (31.12.2026)

Erstes öffentliches Release. Aus HueMusik wird Taktlicht. Einstellungen, Lampenfreigaben, gesperrte Namen und Liedgedächtnis ziehen beim ersten Start um. macOS fragt die Freigaben neu ab und einmal nach dem Zugriff auf den alten Bridge-Schlüssel.

**Neu**

- Bei mehreren Hue Bridges im Netz lässt sich wählen, welche deine ist.
- Suchen und Koppeln lassen sich abbrechen.
- Läuft auf Macs mit Apple-Chip und Intel, ab macOS 14.4.
- Die Vorschau beachtet die macOS-Einstellung „Blinkende Lichter dimmen“. Die echten Lampen blitzen trotzdem.

**Sicherer**

- Der Lampenschutz greift strenger: bei unvollständigen Antworten der Bridge, Lampen in mehreren Räumen und Namen wie „TVMira“.
- Beim Koppeln muss das Zertifikat zur gefundenen Bridge passen. Umleitungen und übergroße Antworten lehnt die App ab.

**Behoben**

- Stille füllt das Liedgedächtnis nicht mehr mit unnützen Einträgen.
- Speichern hält das Licht nicht mehr auf.
- Beim Verbinden von AirPods konnte das Tempo dauerhaft falsch sein.
- Blackout und Strobe bleiben beim Wechsel des Ausgabegeräts gehalten und gehen beim Ruhezustand aus.
- Beenden dauert auch ohne Antwort der Bridge nur wenige Sekunden.
- Beschädigte Einstellungen und Bilder bringen die App nicht mehr zum Absturz.

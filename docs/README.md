---
aliases:
  - RipStation
  - Startseite
tags:
  - ripstation/uebersicht
---
# RipStation · Startseite

Das [Projektgedächtnis](projektgedaechtnis.md) enthält alle Kapitel und den geprüften Softwarestand. Hier findest du den Einstieg nach Aufgabe.

## Erste Schritte

1. [Originale prüfen und Nutzungsregeln lesen](projektgedaechtnis/grundlagen.md)
2. [Station installieren und Laufwerke einrichten](projektgedaechtnis/betrieb.md)
3. [Zielordner auswählen und NAS-Zugriff prüfen](projektgedaechtnis/ausgabe.md)
4. [Disc einlegen, ISO einbinden oder Ordner in die Warteschlange aufnehmen](projektgedaechtnis/auftraege.md)

## Während und nach dem Rip

| Was möchtest du wissen? | Passende Anleitung |
| --- | --- |
| Warum ist die ISO kleiner als die Disc? | [Größenprüfung und Wiederaufnahme](projektgedaechtnis/iso.md) |
| Welche WAV soll ich übernehmen? | [Bitvergleich, AccurateRip und CTDB](projektgedaechtnis/audio.md) |
| Wie wähle ich Titel aus und prüfe die fertige MKV? | [Videoverfahren und Prüfbericht](projektgedaechtnis/video.md) |
| Warum braucht ein UHD-Rip mehr Platz als die fertige Datei? | [Dolby Vision und temporäre Dateien · EN](uhd-dolby-vision.md) |
| Wie finde ich den Fehler nach dem Auswerfen? | [Joblog und Laufwerkshistorie](projektgedaechtnis/fehlersuche.md) |

## Administration und Entwicklung

- **Zugriff** · [Netzwerk und Anmeldung](projektgedaechtnis/netzwerk.md) · [Gesperrten Zugang wiederherstellen · EN](network-login.md#recovery)
- **Wartung** · [Konfigurationsdateien und Logs](projektgedaechtnis/dateien.md) · [Sicherung und Updates](projektgedaechtnis/wartung.md)
- **Code** · [Architektur](projektgedaechtnis/architektur.md) · [API](projektgedaechtnis/api.md) · [Entwicklung und Tests](projektgedaechtnis/entwicklung.md) · [Offene Prüfungen](projektgedaechtnis/pruefstand.md)

## In Obsidian öffnen

Wähle in Obsidian **Ordner als Vault öffnen** und dann den Ordner `docs`. Öffne über **Strg+O** die **Startseite** und füge sie bei Bedarf deinen Lesezeichen hinzu. Du brauchst keine zusätzlichen Plugins.

- **Schnellwechsler** · Suche mit **Strg+O** nach Begriffen wie `CTDB`, `Warteschlange` oder `Dolby Vision`. Die Notizen haben dafür alternative Namen.
- **Suche** · Mit `tag:#ripstation/medien` findest du die Medienkapitel. Mit `tag:#ripstation/technik` findest du die technischen Notizen.
- **Gliederung** · Springe innerhalb einer langen Notiz direkt zur gewünschten Überschrift. **Backlinks** zeigen dir, welche anderen Notizen auf die aktuelle Seite verweisen.

Die Notizen sind offline lesbar. Quellcode, Lizenz und die englische Projekt-README mit Screenshots öffnen sich auf GitHub. Beim Ergänzen von Notizen relative Markdown-Links verwenden, damit die Navigation auch auf GitHub funktioniert.

> [!NOTE]
> Das Installationspaket kann Dateien aus `docs/` enthalten. Bewahre private Notizen, Zugangsdaten und echte Joblogs außerhalb dieses Ordners auf.

---
aliases:
  - Zielordner
  - NAS
  - SMB
  - Dateinamen
tags:
  - ripstation/betrieb
---
# Ausgabe

[Startseite](../README.md) · [Projektgedächtnis](../projektgedaechtnis.md)

**Destinations** akzeptiert absolute lokale Pfade und UNC-Freigaben. Der Browser bietet lokale Volumes, gefundene NAS und gespeicherte Servernamen. Bei fehlender Erkennung `\\Server` direkt öffnen. Windows verwaltet SMB-Zugangsdaten temporär oder dauerhaft. Die Freigabe muss im Konto der Station erreichbar sein. Der Browser-PC stellt keinen Dateispeicher bereit.

[Targets](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/store.rb) wählt `paths[kind]` oder `paths[kind + "_mkv"]`. 2D aus 3D verwendet `bluray_video_mkv`. SBS hat mit `bluray_3d_mkv` ein eigenes Ziel. Erlaubte Platzhalter sind `{LABEL}`, `{DRIVE}`, `{TYPE}`, `{DATE}`, `{TIME}`, `{YEAR}`. Datum und Uhrzeit stammen vom Jobstart. Ordnerjobs tragen virtuelle Namen wie `Folder1`.

Beispiel für ein [Videoziel](video.md) mit Vorlage `\\NAS\Archiv\{TYPE}\{YEAR}` und Film **Beispiel (2024)**. Das Jahr im Pfad ist das Archivierungsjahr, das Jahr im Titel das Erscheinungsjahr. Darunter liegt der Filmordner mit Dateien wie `Beispiel (2024)_t00.mkv` und dem Prüfbericht.

- **Find movie** nutzt IMDb. Standardmäßig wird der erste passende Treffer mit Jahr vorgeschlagen beziehungsweise übernommen. Das gilt auch bei manueller Suche. Poster, Jahr und Schnittfassung prüfen. Ein manuell gesetzter Name hat Vorrang. Lokale Erkennung, TMDB mit eigenem Token, kombinierte Suche oder Abschalten sind einstellbar. Externe Suchen übermitteln Suchbegriffe.
- **Edit title** ändert den Filmtitel oder bei [Audio-CDs](audio.md) den Albumtitel einschließlich Album-Tags. **Rename** dient der reinen Dateisystembenennung. Windows-ungeeignete Zeichen und reservierte Gerätenamen werden bereinigt. Eine ISO behält ihre Endung. Namenskollisionen führen zu ` (2)`, ` (3)` usw.
- [Output](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/output.rb) veröffentlicht nach dem Prüfen aus einem eindeutigen Arbeitsnamen im Ziel. Vorhandene Ergebnisse bleiben erhalten. Nachträgliches Umbenennen setzt einen noch vorhandenen, passenden History-Eintrag voraus. Bei späterer Umbenennung kann ein bereits erzeugter Bericht die ursprünglichen Dateinamen enthalten.
- [WorkFolders](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/work_folders.rb) räumt beim Start leere Arbeitsordner mit bekanntem RipStation-Namensmuster in konfigurierten Zielen auf. Nichtleere Ordner, beliebige fremde Ordner und gespeicherte Teil-ISOs vor manueller Löschung prüfen.

---

← [Quellen und Aufträge](auftraege.md) · [Übersicht](../projektgedaechtnis.md) · [ISO](iso.md) →

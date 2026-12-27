---
aliases:
  - Quellen und Aufträge
  - Warteschlange
  - Batch-Jobs
  - Mount ISO
tags:
  - ripstation/betrieb
---
# Quellen und Aufträge

[Startseite](../README.md) · [Projektgedächtnis](../projektgedaechtnis.md)

Wähle zuerst die Quelle. Sie bestimmt, ob du ein [ISO-Abbild](iso.md), [Audiotracks](audio.md) oder [Videotitel](video.md) speichern kannst.

## Von der Disc zum Auftrag

[Windows](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/windows.rb) ermittelt Laufwerks- und Medieninformationen. [Media](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/media.rb) prüft unter anderem die Verzeichnisse `BDMV`, `VIDEO_TS`, `MPEGAV` und `MPEG2`. Für 3D zählen das 3D-Flag beziehungsweise passende SSIF-Dateien, für UHD der Blu-ray-Index. Die Audio-/Datenunterscheidung nutzt das Inhaltsverzeichnis der CD. Der Volumename allein bestimmt das Format nicht.

| Quelle | Mögliche Ausgabe |
| --- | --- |
| Daten-CD, Daten-DVD, Daten-Blu-ray | ISO |
| Audio-CD, Mixed Mode | Audiotracks der Audiositzung. Der Datenanteil wird auf diesem Weg nicht als ISO gesichert. |
| VCD / SVCD | ISO oder MKV je AVSEQ-Datei über FFmpeg |
| DVD-Video | ISO, MakeMKV, FFmpeg Lossless oder Compressed |
| Blu-ray, UHD-Blu-ray | Wie DVD-Video, zusätzlich MKVToolNix Direct |
| 3D-Blu-ray | ISO, 2D-Basisansicht über MakeMKV, MKVToolNix Direct oder FFmpeg, alternativ automatisches SBS |
| Eingebundene ISO | Verfahren der erkannten Disc-Art oder Batch-Auswahl. Bei ISO-Ausgabe entsteht eine weitere ISO. |
| Disc-Ordner | DVD-Video- oder BDMV-Struktur als MKV-Quelle. Eine gespeicherte ISO-Vorgabe wird im Ordnerjob auf MakeMKV für 2D umgesetzt. |

Nach Einlegen einer physischen Disc wartet die Station zehn Sekunden. Bei vorübergehenden Zugriffsschwierigkeiten sind bis zu zehn weitere Startversuche im Abstand von zehn Sekunden möglich. Ein Medienwechsel beendet die Verarbeitung der ursprünglichen Quelle. Diese Prüfung ist unabhängig von **Additional attempts**. Für gemountete ISOs und reguläre Job-Retries gelten fünf Sekunden, für Ordner entfällt die Anlaufzeit.

## Einzel-ISO und Warteschlange

**Mount ISO** öffnet den Dateibrowser auf dem Stations-PC. Eine lokale oder UNC-Datei einfügen, beispielsweise `\\NAS\Archiv\Beispiel.iso`. Ein Ordner öffnet die Ansicht, eine Datei wird ausgewählt. Windows bindet die ISO schreibgeschützt ein. Die temporäre Karte erscheint auf dem Dashboard. **Eject ISO** prüft Buchstaben und Dateipfad und verlangt eine Bestätigung. Einen aktiven Job vorher abbrechen oder abschließen lassen.

| Wer hat die ISO eingebunden? | Nach Erfolg | Nach Fehler oder Abbruch |
| --- | --- | --- |
| Dashboard, neuer Einzelmount | Automatisch aushängen | Für Prüfung und manuellen Auswurf behalten |
| Batch, von RipStation eingebunden | Aushängen | Ebenfalls aushängen, sonst würde die Reihe Laufwerke belegen |
| Schon vorher in Windows gemountet | Eingebunden lassen | Eingebunden lassen |

**Jobs → Add jobs** akzeptiert ISO-Dateien und Disc-Ordner, optional per rekursiver Suche. Die Auswahl vermeidet doppelte Einträge innerhalb eines Auswahlvorgangs. Dieselbe Quelle kann bewusst mehrfach in der Queue stehen. **Next** öffnet die gemeinsamen Einstellungen, **Add to queue** speichert sie. Vor dem Start lassen sich Film, Name, Reihenfolge und Optionen ändern.

1. **Start queue** startet den ersten ausführbaren Auftrag. Ist dessen Quelle oder Jobklasse belegt, kann ein anderer Auftrag vorgezogen werden. Derselbe Quellpfad wird seriell verarbeitet. Nach Abschluss wartet die Queue fünf Sekunden.
2. **Pause queue** in Jobs hält den Batch an. Eine globale Pause auf dem Dashboard betrifft auch die Laufwerksüberwachung für neue Aufträge. Laufende Rips arbeiten weiter. **Cancel** betrifft den aktiven Auftrag, **Skip** nur den aktuellen Videotitel.
3. **Remove** entfernt einen Eintrag, ohne Quell- oder Zieldateien zu löschen. **Requeue** beginnt einen neuen Durchlauf. Die Queue speichert bis zu 1.000 Einträge, Optionen, Reihenfolge und Laufzustand. Nach Neustart kann sie weiterarbeiten. Unterbrochene Kopien beginnen neu.
4. **Quality tests** erstellt für eine ISO, einen unterstützten Ordner oder ein ausgewähltes Laufwerk eine Serie kurzer Encodes. Die Quelle bleibt pro Serie gebunden. Zum Vergleichen jeweils nur einen Parameter ändern und Bildanfang, Suchsprünge, Ton und Untertitel auf dem Zielgerät prüfen.

## Ressourcen und Änderungen im laufenden Betrieb

| Einstellung | Vorgabe | Wann gilt sie? |
| --- | --- | --- |
| `max_copy_jobs` | 4 | Alle ISO-, Audio-, VCD-, MakeMKV-, Direct- und verlustfreien FFmpeg-Jobs teilen sich diesen Pool. |
| `max_encode_jobs` | 1 | Komprimiertes 2D, SBS und Videotests auf CPU oder GPU. Beide Limits erlauben 1–10. Senken beendet keinen aktiven Job. |
| `retries`, `timeout` | 1, 300 s | Automationswerte werden beim nächsten entsprechenden Check gelesen. Bisherige Versuche und verstrichene Stillstandszeit bleiben erhalten. |
| Auswurf | Erfolg an, Fehler aus | Bei Abschluss. Für ISO-Mounts gelten die Besitzregeln oben. |
| Zielformat, Reader, Pfad, Videoprofil | Pro Auftrag | Die Queue übernimmt Pfade, Formate und Profil beim Hinzufügen. Der aktive Job behält seine Quelle und Einstellungen auch bei automatischen Retries. |
| Audioformat und Encoderparameter | WAV | Bis zum Finalisieren änderbar. Bei Änderung während der Konvertierung werden Tracks aus der gewählten WAV neu erzeugt. Lesemodus und Durchläufe bleiben unverändert. |
| Name und Metadaten | Pro Auftrag | Bis zum jeweiligen Übernahmepunkt änderbar. Während der Veröffentlichung sind Änderungen gesperrt. |

[RipProgress](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/rip_progress.rb) verwendet Messpunkte im Abstand von zehn Sekunden über maximal fünf Minuten. Fortschrittseinheiten hängen von der Phase ab, etwa Bytes, Wiedergabezeit, Frames oder PCM-Daten. **Left in step** bezieht sich nur auf die aktuelle Phase. Nach 30 Sekunden ohne Fortschritt verschwindet die Prognose. Das ist unabhängig vom konfigurierten Stillstandsabbruch.

---

← [Betrieb](betrieb.md) · [Übersicht](../projektgedaechtnis.md) · [Ausgabe](ausgabe.md) →

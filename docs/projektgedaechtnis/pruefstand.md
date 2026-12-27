---
aliases:
  - Offene Prüfungen
  - Praxistests
tags:
  - ripstation/technik
---
# Offene Prüfungen

[Startseite](../README.md) · [Projektgedächtnis](../projektgedaechtnis.md)

Diese Punkte beschreiben den zuletzt bekannten Prüfstand und sind keine Zusage für jede Hardware.

| Bereich | Belegt | Noch zu prüfen |
| --- | --- | --- |
| [MKVToolNix Direct](video.md) | Der Windows-Test nutzt echtes mkvmerge mit einer erzeugten Playlist und blockiert FFprobe-Zugriffe auf die Quelle während des Rips. | Die konkrete Disc, bei der MakeMKV durchlief, mit derselben Playlist erneut vergleichen. Ein Erfolg ist noch nicht bestätigt. |
| MakeMKV | Robot-Antworten und Zuordnung von Playlist zu abweichender Titel-ID sind simuliert getestet. | Auf einem echten Mehrtitelmedium Kapitel, Zuordnung, Abwahl, Skip und Laufzeit der Wiederholungsscans prüfen. |
| Hardware-Encoding | Intel QSV wurde auf einer realen Station verwendet. | NVIDIA NVENC und AMD AMF benötigen physische Tests. Verfügbarkeitsprüfungen im Build ersetzen keinen Player-Test. |
| [Windows-Power](netzwerk.md#herunterfahren) | Fehler 1271 einschließlich Exit 247 wurde simuliert. Windows-Sitzung und Rechteabfrage sind separat getestet. | Gesperrte, angemeldete Station mit gesicherten Anwendungen prüfen. |
| Optische Laufwerke und [SMB](ausgabe.md) | Tests prüfen simulierte Fehler, ISO-Mounts und Wiederaufnahmegrenzen. | Reale Disc-Wechsel, Geschwindigkeitsverhalten, Auswurf und Verbindungsabbrüche am eingesetzten NAS prüfen. |

Die interne Wiederholungsstrategie von MakeMKV ist nicht belegt. Aus einem erfolgreich gespeicherten Titel lässt sich weder eine bestimmte Sektorgröße noch eine automatische Geschwindigkeitsregelung ableiten. Bei späteren Vergleichen die Beobachtung, den Fehlertext und die vermutete Ursache getrennt festhalten.

---

← [Entwicklung und Tests](entwicklung.md) · [Übersicht](../projektgedaechtnis.md)

---
aliases:
  - Joblog
  - Laufwerkshistorie
  - Fehlerdiagnose
tags:
  - ripstation/betrieb
---
# Fehlersuche

[Startseite](../README.md) · [Projektgedächtnis](../projektgedaechtnis.md)

Zuerst Auftrag, Quelle, Laufwerksmodell, Modus, konkreten Titel, erwartete und tatsächlich erreichte Zeit festhalten. In **History & logs** den passenden Auftrag öffnen, **Job log → Download full log** wählen und den ersten relevanten Fehler vor der Zusammenfassung suchen. Der angezeigte Ausschnitt umfasst nur die letzten 192 KiB. Die Ruby-Konsole dient dem Serverbetrieb.

| Beobachtung | Prüfschritt |
| --- | --- |
| Kein neuer Rip | **Drives**, globalen Pausenzustand, freie Slots, Startwartezeit, Tool-Reparatur, Zielpfad und eventuell ausstehende Entscheidung prüfen. |
| Ein Auftrag bleibt in [Jobs](auftraege.md) stehen | Queue gestartet? Quelle schon belegt? Läuft eine Qualitätsserie? Ist ein vorheriger ISO-Auswurf fehlgeschlagen? Batch- und Stationspause getrennt prüfen. |
| `Unknown device` direkt nach Einlegen | Physisches Laufwerk, Laufwerksbuchstaben und Erkennung in Windows kontrollieren. Bei einer ISO prüfen, ob der Mount noch zum erwarteten Pfad gehört. |
| [MakeMKV gelingt, Direct oder FFmpeg scheitert](video.md) | Dieselbe Disc, Playlist, Schnittfolge und Laufzeit vergleichen. MakeMKV verwendet eigene IDs. Bei Direct zuerst die Identifikation und Trackzuordnung, bei FFmpeg den ersten FFprobe-Fehler lesen. Erfolg bei einem Verfahren beweist keine bestimmte Fehlerursache. |
| `Source access (content protection)` | Vom physischen Lesefehler unterscheiden. Weitere Leseversuche beheben keinen verweigerten Zugriff. Nur zulässige, lesbare Quellen verarbeiten. |
| `Disc read error` oder `Input ended early` | Exakte Position, Reader, Restlaufzeit und Wiederholungsbudget prüfen. Eine frühe Eingabegrenze allein beweist keinen defekten Sektor. |
| `Playlist identification` oder `Track identification` | Erkennung der MPLS, referenzierte Clips, PIDs, Sprachen und Codec-Unterstützung vergleichen. Bei unklarer Titelauswahl reichen zur ersten Analyse oft Log und kleine Playlist-Dateien. |
| `MKV muxing` oder `Output verification` | Erste Werkzeugwarnung, Trackliste, Kapitel, Laufzeit und Zielplatz prüfen. Bei Direct kann eine Warnung den Titel stoppen. |
| Bildfehler am Anfang, danach normal | Den Start ab 0 und nach einem Sprung vergleichen. Joblog auf Zeitstempelsprünge prüfen. Ein früherer Fall verschwand durch neues Paket-Interleaving ohne Neukodierung. Das ist keine allgemeine Diagnose für Intel-GPUs. |
| `Reading 3D` dauert lange | Zwei Ansichten, Segmentzahl, NAS-Leserate, Windows-Temp und lokalen freien Platz prüfen. Ein schnellerer GPU-Encoder beschleunigt das Einlesen nicht automatisch. |
| GPU-Encoder fehlt oder Sitzung kann nicht erstellt werden | **System** auf dem Stations-PC, Treiber und tatsächlich verfügbare Hardware prüfen. Mit einem kurzen Test im gleichen Windows-Konto beginnen. |
| [Audio bleibt bei gleicher Geschwindigkeit](audio.md) | Angeforderte und gemessene Werte mehrerer Durchgänge vergleichen. Der erste Durchgang fordert absichtlich die Höchstgeschwindigkeit an. |
| `Cannot publish file` oder [NAS-Verlust](ausgabe.md) | Freigabe unter dem Stationskonto prüfen. Schreibrecht allein genügt nicht zum Verschieben. Zuerst protokollierten Arbeitsordner und fertige Dateien sichern. |
| Windows lehnt Shutdown ab | Exitcode, vollständige Windows-Meldung, Sitzung und Recht prüfen. Für 1271 gilt die gesonderte [Sperrbildschirmregel](netzwerk.md#herunterfahren). |

**Last rip → Job log** bleibt nach Auswurf verfügbar. **Details → Drive history** zeigt ältere Jobs, **Drive text log** kombiniert erhaltene Logs desselben Buchstabens. Ein Buchstabe kann mehrere ISOs bezeichnet haben. **Jobs → Recent drive rips** zeigt bis zu zehn frühere physische Rips.

History, Betriebslogs und Login-Log zeigen jeweils bis zu 500 aktuelle Einträge. Die Aufbewahrung der täglichen Logs ist auf 30 Tage voreingestellt. Die Löschoptionen für „älter als 24 Stunden“ oder „alle“ wirken auf den ganzen Bereich, auch bei gesetztem Filter. Wer Betriebslogs löscht, entfernt auch die zugehörigen Login- und Joblogs. Sperren bleiben bestehen. Das Löschen der History verändert **Completed** und **Failed** und entfernt zugehörige Berichts- und Umbenennungszugriffe. Die gespeicherten Medien bleiben erhalten. **Completed** kann Teilergebnisse umfassen. Zusätzlich nach **Incomplete** filtern.

---

← [Wartung](wartung.md) · [Übersicht](../projektgedaechtnis.md) · [Entwicklung und Tests](entwicklung.md) →

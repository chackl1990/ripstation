---
aliases:
  - Blu-ray
  - MakeMKV
  - MKVToolNix Direct
  - FFmpeg
  - 3D SBS
tags:
  - ripstation/medien/video
---
# Video

[Startseite](../README.md) · [Projektgedächtnis](../projektgedaechtnis.md)

Wähle das Verfahren unter **Destinations**. Prüfe bei mehreren Titeln die [Auftragsauswahl](auftraege.md) und bei unvollständigen Dateien das [Joblog](fehlersuche.md).

## Welches Verfahren liest was?

Der Standard für Videoquellen ist [ISO](iso.md). Für MKV ist die Auswahl pro Medienart gespeichert. Die Schlüsselnamen sind wichtig für Jobs, Einstellungen und Import älterer Sicherungen.

| Einstellung | Leseweg und technische Grenze |
| --- | --- |
| `mkv` bei VCD/SVCD | FFmpeg kopiert Bild und Ton je AVSEQ-Datei. Die Mindestlänge für Filmtitel greift hier nicht. |
| `mkv` bei DVD, Blu-ray und UHD | MakeMKV ermittelt seine eigenen Titel. Die Station speichert jeden ausgewählten Titel einzeln. |
| `mkv_2d` bei 3D | MakeMKV mit anschließender Prüfung und bei AVC verlustfreiem Herauslösen der 2D-Basisansicht. |
| `mkvmerge` | **MKVToolNix Direct** für Blu-ray, UHD und 2D aus 3D. Eingang über MPLS und `mkvmerge -J`, FFprobe erst an der erzeugten MKV. |
| `ffmpeg_copy` | **FFmpeg (Lossless)** analysiert die Quelle mit FFprobe. Kopiert unterstützte Spuren ohne Videoneukodierung. Für bestimmte Blu-rays mit bekannter Größe gibt es eine eigene Wiederaufnahme. |
| `ffmpeg_encode` | **FFmpeg (Compressed)** erzeugt H.264 oder H.265 mit dem 2D-Profil. Der Testmodus gilt nur für die komprimierte Ausgabe. |
| `mkv` bei 3D | **3D MKV · Automatic** erstellt aus beiden Augenansichten ein Side-by-Side-Video. Die explizite Batch-Auswahl **2D MKV · MakeMKV** wird bei 3D auf `mkv_2d` umgesetzt. |

## Auswahl, Laufzeit und Dateinamen

Die Mindestlänge beträgt zehn Minuten, einstellbar von 0 bis 240. Bei der eigenen Blu-ray-Auswahl summiert [DiscTitles](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/disc_titles.rb) die Schnittintervalle aus den MPLS-PlayItems in 45.000 Ticks pro Sekunde. Die Größe einer M2TS-Datei oder die Dauer eines einzigen Segments genügt dafür nicht. Die 3D-Auswahl liegt in [BlurayIndex](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/bluray_index.rb). [PlaylistReview](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/playlist_review.rb) liefert für unterstützte Quellen einen zusätzlichen libbluray-Vergleich.

Identische Schnittfolgen mit passenden Kapitel- und Sprachinformationen lassen sich zusammenfassen. Regelmäßig wiederholte Sequenzen und bestimmte kurze Intros mit oft wiederholtem Abschlussclip werden als Schleifen ausgewiesen. Zwei ähnliche Laufzeiten allein sind kein Duplikatnachweis. Unterschiede können aus einer zweiten Augenansicht, lokalisierten Vor- und Abspännen, Episoden, unterschiedlichen Fassungen oder Extras stammen. Bei einem vermeintlich fehlenden Film zuerst Playlist, Segmentfolge, Sprache und Kapitel vergleichen.

Über **Dashboard → Playlists** lassen sich wartende Titel abwählen und bis zur Übernahme wieder einschalten. **Skip → Skip title** beendet nur den laufenden Titel. Die erste Auswahl startet automatisch. [StereoTitles](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/stereo_titles.rb) synchronisiert Auswahl, Übernahme, Abbruch und Abschluss. Ein verspäteter Klick darf niemals den nächsten Titel treffen. Fertige Dateien behalten ihre Nummern, auch bei Lücken.

**MakeMKV** verwendet in der Station `info` im Robot-Modus mit derselben Quelle und Mindestlänge wie der spätere Kopiervorgang. [Video](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/video.rb) liest aus `TINFO` die Felder 8 (Kapitel), 9 (Laufzeit), 16 (Quelle) und 25 (Segmente). Eine Playlist `00002.mpls` kann die MakeMKV-ID 7 haben. Für den Aufruf und die Endung `_t07.mkv` zählt die ID. Bei gleichen MPLS-Namen wird die ID zusätzlich angezeigt, ohne MPLS erscheint `MakeMKV title <ID>`. Jeder Aufruf kann die Quelle erneut scannen. Eine erfolgreiche Zusammenfassung, genau eine Datei und deren Prüfung gehören zusammen. Die Spurauswahl im MakeMKV-Profil beeinflusst das Ergebnis. Der ältere Sammelaufruf `all` existiert für direkte Task-Aufrufe ohne Titelauswahl.

## Direct, FFmpeg und UHD

[MKVToolNix Direct](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/dolby_vision.rb) prüft Erkennung, Reihenfolge der referenzierten Clips, Stream-IDs und unterstützte Tracks. Danach erhält mkvmerge die ursprüngliche Playlist. Die Kapitel stammen aus der Titelzeitleiste. `--abort-on-warnings` kann bereits bei einer Warnung den Titel stoppen. Es gibt keinen automatischen Wechsel des Readers. FFprobe prüft die Ausgabedatei. Für die Eingangsprüfung nicht von mkvmerge gemeldete HDR-Metadaten lassen sich so nicht unabhängig vergleichen.

[FFmpegVideo](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/ffmpeg_video.rb) kann bei fehlenden erwarteten Spuren die Eingangsanalyse bis auf 30 Sekunden beziehungsweise 128 MiB erweitern. Ein kurzer Vorspann kann sonst die Erkennung nachfolgender Audiospuren verhindern. Die Analyse ersetzt keine Prüfung des fertigen Films. Für DVD- und Blu-ray-Quellen benötigt die Station den passenden FFmpeg-Full-Build.

Bei separaten Dolby-Vision-Ebenen benötigt der verlustfreie UHD-Weg mkvmerge. Das Ergebnis muss für die erkannte Profile-7-Kombination Basis, Erweiterung und RPU erhalten. Eine unklare zweite Videospur darf nicht stillschweigend entfernt werden. **FFmpeg (Lossless)** kann eine nicht direkt erkannte, lesbare Playlist im Ziel temporär vorbereiten. `uhd_stage_playlist` ist standardmäßig aktiv. Platz für Zwischendaten und Ziel-MKV einplanen. Dieses Verfahren gehört nicht zum Direct-Modus. Siehe [UHD und Dolby Vision](../uhd-dolby-vision.md).

## Zwei verschiedene Arten der Wiederherstellung

| Situation | Verhalten im laufenden FFmpeg-Lossless-Auftrag |
| --- | --- |
| Quelle endet vor der erwarteten Bytezahl | [VideoReader](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/video_reader.rb) startet den Eingang mit Überlappung am letzten bestätigten Stand neu. Bytefolge und Disc müssen passen. Das Budget kommt aus **Additional attempts**, standardmäßig ein weiterer Versuch. |
| Daten kommen an, Transportpakete zeigen Auffälligkeiten | [PacketWindow](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/packet_window.rb) untersucht M2TS-Pakete und versucht, betroffene Bereiche bis zu zehnmal nachzulesen. Bei geeignetem physischem Laufwerk wird dafür 1× angefordert und anschließend die Geschwindigkeit zurückgesetzt. Ein Laufwerk kann die Anforderung ignorieren. |
| Rest bleibt unlesbar | Eine ausreichend prüfbare Datei kann mit Warnung erhalten bleiben. Bei mindestens einer Sekunde fehlender Dauer kennzeichnet der 2D-Weg sie als `.incomplete.mkv`. Eine unbrauchbare Ausgabe wird verworfen. |

Der besondere Reader erfordert eine geeignete Blu-ray-Quelle, eine positive Größenangabe und aktivierte Wiederholungen. Er gilt nicht für DVD, MakeMKV, Direct, separate Dolby-Vision-Zusammenführung, Kompression oder Testclips. Der Kontrollpunkt wird nicht dauerhaft gespeichert. Ein manueller Retry ergänzt keine vorhandene MKV. Details stehen im [Abschnitt zur Wiederaufnahme](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/README.md#resuming-a-blu-ray-read).

## 2D-, 3D- und Hardwareprofile

[BD3D und Video2D](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/bd3d.rb) definieren getrennte Profile. Standard sind CPU, H.264 und **High**. Voreinstellungen berechnen ihren Qualitätswert aus Codec und Encoder. Erst **Custom** macht den jeweiligen Zahlenwert editierbar.

| Encoder | Maß | Hinweise |
| --- | --- | --- |
| CPU | CRF | Software-Encoding über x264 oder x265 |
| Intel QSV | ICQ | Für H.265 optional kürzere IDR-Abstände zur Player-Kompatibilität |
| NVIDIA NVENC | CQ | Unterstützung in der laufenden Windows-Sitzung prüfen |
| AMD AMF | QVBR | Unterstützung in der laufenden Windows-Sitzung prüfen |

Die Qualitätszahlen sind herstellerübergreifend nicht gleichwertig. **Speed**, **Balanced** und **Quality** steuern die Arbeitsweise des Hardware-Encoders. Ein fehlgeschlagener Encodercheck stoppt das gewählte Verfahren. Kein stiller CPU-Fallback. Das GPU-Joblimit von standardmäßig 8 GB ist ein Windows-Prozessspeicherlimit, keine zugesicherte VRAM-Zuteilung. 0 deaktiviert die Begrenzung. Siehe [EncoderProbe](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/encoder_probe.rb) und [Windows-Jobobjekt](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/windows_encode.rb).

Für 3D liest RipStation MPLS und CLPI und ordnet die AVC- und MVC-Ansichten einander zu. AviSynth+ und MVCSource liefern die Augenansichten in der ermittelten Reihenfolge an FFmpeg. Je unterstütztem Titel landen Tonspuren und zuschaltbare PGS-Untertitel aus dem Haupttransportstrom sowie Kapitel in der MKV. LPCM wird verlustfrei umgepackt. Die räumliche Darstellung der Untertitel hängt vom Player ab.

- Bei 1080p je Auge ergibt Half SBS 1.920 × 1.080 und Full SBS 3.840 × 1.080. Vorgaben vor `.mkv` sind `.3D.HSBS` und `.3D.SBS`. Die Kennzeichen sind pro Layout editierbar. Ein passender Name garantiert keine Player-Kompatibilität.
- **Test clip only** steht anfangs aus. Dauer 1–240 Minuten, Vorgabe zehn. Der 3D-Test wählt einen ausreichend langen unterstützten Titel und begrenzt die Pakete beider Ansichten vor dem Lesen. Ein sicherer Schnitt kann etwas früher liegen. Ein Testclip ersetzt kein vollständiges Archiv.
- Für den vollständigen 3D-Job wird je Titel temporärer Platz unter Windows benötigt, auch bei NAS-Ziel. Basisstrom, extrahierte Videoströme und Indizes können mehrere Dutzend GB beanspruchen. Das Ziel hält zusätzlich die MKVs. Die Verarbeitung erfolgt automatisch, ohne manuellen externen Projekteditor.

## Videobericht lesen

[VideoVerification](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/video_verification.rb) liest nach regulären MKV-Jobs die gespeicherten Dateien erneut mit FFprobe. Dieser zusätzliche Durchlauf belastet bei UNC das Netzwerk. Testclips durchlaufen eigene Prüfungen. **Video report** ist über Dashboard, Jobs und History erreichbar. Im Zielordner steht `VideoRipVerificationReport.txt`.

1. Pro Spur Start, Ende, Dauer, Paketanzahl und fehlende Zeitangaben prüfen. Der Scanner puffert zur Sortierung von Videobildern bis zu 16 Pakete.
2. **Audio minus video** zeigt den Abstand am Anfang und Ende. Positive Werte bedeuten späteren Ton. **Change** ist die Änderung zwischen diesen beiden Abständen. Ein gleichbleibender Versatz und eine zunehmende Drift sind unterschiedliche Befunde.
3. Lücken und Überlappungen über 2,5 ms werden aufgeführt. Einzelbilder über dem 1,5-Fachen der mittleren Bilddauer werden gesondert erfasst. Pro Spur stehen die ersten 200 Ereignisse, Gesamtzahl und größte Abweichung im Bericht. Abweichungen über 8 ms, Audioabstände oder Änderungen über 80 ms und unvollständige Zeitangaben verlangen besondere Prüfung.
4. Die betroffene Stelle ansehen und mit dem Joblog vergleichen. Standbilder und Audiopadding können absichtlich vorkommen. Eine lückenlose Zeitachse beweist weder Lippensynchronität noch vollständigen Bildinhalt. Das Überspringen beschädigter Pakete garantiert keinen synchronen Ton.

---

← [ISO](iso.md) · [Übersicht](../projektgedaechtnis.md) · [Audio](audio.md) →

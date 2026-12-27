# Architektur

[RipStation · Projektgedächtnis](../projektgedaechtnis.md)

[Verantwortlichkeiten](#verantwortlichkeiten) · [Ablauf eines Rips im Code](#ablauf-eines-rips-im-code)

## Verantwortlichkeiten

RipStation ist eine dateibasierte Ruby-Anwendung ohne Datenbank. Die englische Dark-Mode-Oberfläche besteht aus lokalen JavaScript-Modulen und Tabler-Ressourcen. Puma stellt die HTTP-Schnittstelle im Ruby-Prozess bereit. Lang laufende Kopien und Reparaturen werden von Hintergrundarbeitern und separaten Werkzeugprozessen ausgeführt.

| Schicht | Wichtige Dateien | Zuständigkeit |
| --- | --- | --- |
| Start | [ripstation.rb](../../app/ripstation.rb), [launch.ps1](../../install/launch.ps1) | Arbeitsverzeichnis, Konsolenausgabe, Instanzsperre, Gerät, Server, Neustart und Update-Übergabe |
| HTTP | [station_server.rb](../../app/station_server.rb), [web.rb](../../app/web.rb) | Puma, Host- und Adressprüfung, Sitzungen, statische Ressourcen, JSON, Downloads und Power-Aktionen |
| Koordination | [station.rb](../../app/station.rb), [store.rb](../../app/store.rb) | Laufwerkszustände, Sperren, Reservierungen, Einstellungen, Zielauflösung und Journal |
| Batch und Images | [iso_queue.rb](../../app/iso_queue.rb), [batch_drives.rb](../../app/batch_drives.rb), [image_drives.rb](../../app/image_drives.rb), [iso_image.ps1](../../app/iso_image.ps1) | Persistente Auswahl und Reihenfolge, Laufwerksbelegung, virtuelle Quellen, Zuordnung und Auswurf |
| Dateizugriff | [file_browser.rb](../../app/file_browser.rb), [windows_smb.rb](../../app/windows_smb.rb), [disc_folders.rb](../../app/disc_folders.rb) | Stationseigener Browser, SMB und Prüfung von Disc-Verzeichnissen |
| Ausführung | [rip.rb](../../app/rip.rb), [job_log.rb](../../app/job_log.rb), [output.rb](../../app/output.rb) | Dispatch, Prozessausgabe, Fortschritt, Abbruch, Übernahme von Ergebnissen und Bereinigung |
| Video | [video.rb](../../app/video.rb), [ffmpeg_video.rb](../../app/ffmpeg_video.rb), [dolby_vision.rb](../../app/dolby_vision.rb), [stereo.rb](../../app/stereo.rb), [preview.rb](../../app/preview.rb) | MakeMKV und VCD, 2D-Pipeline, mkvmerge, gemeinsame Titelverarbeitung, 3D und Vorschau |
| Audio | [audio.rb](../../app/audio.rb), [audio_pass.rb](../../app/audio_pass.rb), [audio_wave.rb](../../app/audio_wave.rb), [audio_tracks.rb](../../app/audio_tracks.rb), [audio_report.rb](../../app/audio_report.rb) | Einlesen, Abgleich, Auswahl, Ausgabe und Bericht |
| Metadaten | [movies.rb](../../app/movies.rb), [album_lookup.rb](../../app/album_lookup.rb), [music_brainz.rb](../../app/music_brainz.rb), [audio_tags.rb](../../app/audio_tags.rb) | Treffer, Cover, manuelle Wahl, Titel und Tags |
| Windows-Integration | [windows.rb](../../app/windows.rb), [windows_processes.rb](../../app/windows_processes.rb), [system_usage.rb](../../app/system_usage.rb), [windows_gpu.rb](../../app/windows_gpu.rb) | Gerätezugriff, Prozesse, Systemauslastung und GPU-Messwerte |
| Pflege | [backup.rb](../../app/backup.rb), [record_files.rb](../../app/record_files.rb), [release.rb](../../app/release.rb), [updates.rb](../../app/updates.rb), [ruby_installer.rb](../../app/ruby_installer.rb) | Import, Export, Datensätze, App- und Runtime-Updates |
| Browser | [app.js](../../wwwroot/app.js), [settings.js](../../wwwroot/settings.js), [jobs.js](../../wwwroot/jobs.js), [iso.js](../../wwwroot/iso.js) | Navigation, Karten, Aktionen, Einstellungen, Warteschlange und Dateiauswahl |

## Ablauf eines Rips im Code

1. `app/ripstation.rb` sperrt `tmp/running.lock` exklusiv. Der Listener wird vor den Kopierarbeitern gebunden. Ein Portkonflikt soll keine unbeaufsichtigten Aufträge hinterlassen. `Station#start` startet Überwachung, Batch, Hilfsprogramme und Reparatur. Die einmalige Bereinigung der Zielordner läuft vor neuen Arbeitsverzeichnissen.
2. `Station` gleicht überwachte Quellen ab, prüft Medienidentität, Auswahl und freie Slots. Ein Mutex schützt gemeinsam veränderte Zustände. Langsame Netz- und Werkzeugaufrufe möglichst außerhalb der Sperre halten. Der Browser erhält über `snapshot` Kopien der darstellbaren Daten.
3. Der gestartete Rip erhält eine `job_id` und eine eigene `log_id`. Ein Batch-Eintrag hat zusätzlich seine beständige Queue-ID. Laufwerksbuchstaben können wiederverwendet werden. Aktionen für Titel und Berichte deshalb der richtigen ID zuordnen.
4. `Station#start_copy` übergibt Konfiguration, Disc-Prüfung, aktuelle Automation, Namensauflösung, Abbruch und Fortschritt an `Task`. `Task#run` wählt Video, Audio oder ISO. `Task#execute` liest die Werkzeugausgabe laufend, beobachtet den Fortschritt und reagiert auf Abbruch oder Stillstand.
5. `save_video_titles` wird auch für 2D und MakeMKV genutzt, obwohl die Methode in `stereo.rb` steht. Sie verwaltet aktiven Titel, Überspringen, Einzelprobleme und erhaltene Ergebnisse. `with_title_file` schützt abgeschlossene Titel und räumt nicht bestätigte Ausgaben auf.
6. Erst nach den jeweiligen Prüfungen wird das Ergebnis über `finish_output` veröffentlicht. `Station` überträgt den Ausgang in History und Log, aktualisiert die Karte und entscheidet über den Auswurf. Ein Status `completed` kann Warnungen oder unvollständige Titel enthalten. Für Auswertungen auch `size_warning`, `audio_warning`, `stereo_warning`, `video_errors` und `video_incomplete` berücksichtigen.

Typische Batch-Zustände sind `waiting`, `mounting`, `queued`, `running` und `ejecting`. Endzustände sind `completed`, `failed`, `cancelled` oder `skipped`. Nicht jede Quelle durchläuft jeden Zustand. Die aktuelle Phase innerhalb eines Rips, der Zustand eines Titels und der Queue-Zustand sind drei getrennte Informationen.

---

← [Netzwerk und Anmeldung](netzwerk.md) · [Übersicht](../projektgedaechtnis.md) · [API](api.md) →

---
aliases:
  - Entwicklung und Tests
  - Simulation
  - Testauswahl
tags:
  - ripstation/technik
---
# Entwicklung und Tests

[Startseite](../README.md) · [Projektgedächtnis](../projektgedaechtnis.md)

Für Änderungen zuerst die [zuständigen Module](architektur.md) bestimmen. Die [offenen Prüfungen](pruefstand.md) zeigen, wo zusätzlich echte Hardware benötigt wird.

## Simulation starten

Auf Windows diesen Befehl im Installationsordner ausführen.

```powershell
.\runtime\bin\ruby.exe app\ripstation.rb --demo
```

Auf Linux setzt der Start Ruby, Entwicklungsdateien und einen Compiler voraus.

```sh
gem install puma -v 8.2.0
ruby app/ripstation.rb --demo
```

Die Simulation läuft standardmäßig auf [127.0.0.1:3000](http://127.0.0.1:3000/) und verwendet ein eigenes Admin-Passwort. `PORT` überschreibt den Demo-Port. Die simulierten Laufwerke und Freigaben greifen nicht auf reale Discs oder NAS-Ziele zu. Der Audio-Encodertest nutzt echtes FFmpeg. Für den Dashboard-Test stehen [Browser-Szenarien](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/test/browser.py) mit Playwright und Chromium bereit.

## Welche Prüfung gehört zu welcher Änderung?

| Änderung | Tests im Repository |
| --- | --- |
| Laufwerksstatus, Aktionen, Dateinamen, ETA | `test/station_test.rb`, `test/output_test.rb`, `test/rip_progress_test.rb` |
| Anmeldung, Pfade, Prozesse, Import | `test/admin_test.rb`, `test/files_test.rb`, `test/process_test.rb`, `test/backup_test.rb` |
| ISO, Batch und Windows-Mounts | `test/iso_test.rb`, `test/windows_iso.rb` |
| Playlists, 2D, Direct, 3D und Zeitstempel | `test/video_2d_test.rb`, `test/preview_test.rb`, `test/video_disc_fixture.rb`, `test/windows_preview.rb` |
| Audio und CTDB | `test/audio_test.rb` und `test/audio.ps1` mit CUETools-Bibliotheken |
| Anwendung, Launcher und Ruby-Updates | `test/update_test.rb`, `test/swap.ps1`, `test/update.ps1`, `test/runtime.ps1`, `test/launcher.ps1` |
| GUI und Bereitstellung | `test/browser.py`, `install/package.ps1` und Windows-Prüfungen im Workflow |

Für die zuletzt geänderten Video- und Anmeldepfade eignen sich diese lokalen Tests mit Minitest, FFmpeg und FFprobe.

```sh
ruby test/video_2d_test.rb
ruby test/station_test.rb -n /makemkv/
ruby test/admin_test.rb
```

Das Installations-ZIP enthält keinen Testbaum. Für die Entwicklung die Repository-Kopie mit `test/` und `.github/` verwenden. Die [vollständige Testanleitung](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/README.md#development-and-tests) beschreibt zusätzliche Programme und Umgebungsvariablen. Windows-Tests mit Laufwerksaktionen, Installation oder Rollback in einer isolierten Testumgebung ausführen. [Test](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/.github/workflows/test.yml) prüft Ruby und Windows sowie auf `main` das Updatepaket. [Windows release](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/.github/workflows/release.yml) ist ein separater Ablauf für Versionstags. Ein Push auf `main` erstellt kein Release.

## Regeln für die nächste Änderung

- Bei neuen Einstellungen Defaults, Validierung und Migration in `store.rb`, GUI, lokale Beschränkungen, ältere Backups und gegebenenfalls `IsoQueue::PROFILE` beziehungsweise `SAVED` zusammen prüfen. Klar festlegen, ob der Wert live oder erst für den nächsten Job gilt.
- Bei neuen Readern Medienerkennung, Eingangsprüfung, Jobklasse, benötigte Tools, Titelwahl, Abbruch, Zielkonflikte, Verifikation und Bericht getrennt testen. Keine stillen Codec-Wechsel und keine Veröffentlichung eines ungeprüften Teilergebnisses als vollständigen Film.
- Bei API-Änderungen neben Erfolg auch unberechtigte, veraltete oder ungültige Anfragen testen. Die Anmeldung und lokalen Einschränkungen müssen auch hinter dem Proxy gelten.
- Bei Änderungen an nativen Komponenten die reproduzierbaren Builds [Puma](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/install/build-puma.sh) und [libbluray](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/install/build-bluray.sh) zusammen mit Manifest und Windows-Tests prüfen.
- Das Projektgedächtnis bei fachlichen Änderungen aktualisieren. Bei einem neuen Prüfstand den Commit im [Inhaltsverzeichnis](../projektgedaechtnis.md) und in den GitHub-Links gemeinsam aktualisieren. Beispiele und Links prüfen und offene Tests erst nach tatsächlicher Bestätigung schließen.
- Neue Notizen auf der [Startseite](../README.md) und im [Inhaltsverzeichnis](../projektgedaechtnis.md) eintragen. Im YAML-Kopf Suchnamen unter `aliases` und einen passenden Themenpfad unter `tags` ergänzen. Relative Markdown-Links innerhalb von `docs/` funktionieren auch ohne Internet.

---

← [Fehlersuche](fehlersuche.md) · [Übersicht](../projektgedaechtnis.md) · [Offene Prüfungen](pruefstand.md) →

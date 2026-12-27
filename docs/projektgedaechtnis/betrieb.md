---
aliases:
  - Erstinstallation
  - Einstellungen
  - Startskripte
  - Tools & processes
tags:
  - ripstation/betrieb
---
# Betrieb

[Startseite](../README.md) · [Projektgedächtnis](../projektgedaechtnis.md)

Für die Einrichtung brauchst du Zugriff auf den Stations-PC. Prüfe die [Zielordner](ausgabe.md), bevor du [Laufwerke und Aufträge](auftraege.md) aktivierst.

## Erstinstallation

1. Einen beschreibbaren lokalen Ordner wie `C:\RipStation` wählen. Mit dem späteren Stationskonto anmelden. In diesem Konto Zugriff auf Laufwerke und Zielordner einschließlich Erstellen, Umbenennen und Löschen prüfen.
2. `install\install.bat` ausführen. Die Aufgabe `RipStation-<Benutzer-SID>` läuft bei Anmeldung interaktiv mit normalen Rechten. Dadurch stehen die Windows-Sitzung, die dort gestarteten Programme und die SMB-Anmeldungen des Benutzers zur Verfügung.
3. Direkt am PC [http://127.0.0.1:8080/](http://127.0.0.1:8080/) öffnen und das Admin-Passwort setzen. Unter **Settings → Tools & processes** auf fehlende Komponenten achten. Bei **Setup ready** die geprüfte Installationsdatei auf dem PC ausführen.
4. In **Destinations** Ausgabeformat und Ziel für jede benötigte Medienart einstellen. **Test write** kann einen Ordner anlegen, schreibt eine temporäre Probe und entfernt sie wieder. Für ein Netzlaufwerk auch Umbenennen und freien Speicher unter dem Stationskonto prüfen.
5. Unter **Automation** zunächst Fehlerverhalten, Auswurf und Parallelität prüfen. Erst dann in **Drives** die Laufwerksbuchstaben aktivieren und speichern. Die Werkseinstellung enthält keine Laufwerke. Bereits eingelegte Discs können sofort einen Auftrag auslösen.
6. Mit einem bekannten Medium testen. Ergebnis im Ziel öffnen, Laufzeit oder Größe kontrollieren und den Auftrag in **History & logs** nachsehen. Danach LAN und weitere Laufwerke freigeben.

`start.bat` und `stop.bat` steuern die Station. Das Schließen des Browsers oder Sperren von Windows lässt sie weiterlaufen. Abmelden beendet die interaktive Sitzung. Eine laufende Kopie vor Abmeldung, Neustart oder Wartung abschließen lassen.

## Oberfläche und Einstellungen

| Bereich | Funktion und Wirkung |
| --- | --- |
| Dashboard | Eine Karte pro Laufwerk oder aktivem Ordner. Quelle, Titel, Phase, Fortschritt, Restzeit, Warnungen und verfügbare Aktionen. Die Karten verteilen sich auf bis zu drei Spalten. |
| Jobs | Warteschlange, Qualitätsserien, Auslastung beider Jobgrenzen und letzte physische Rips. |
| History & logs | Ergebnisse, Berichte, Ereignisse, Login-Protokoll sowie Textlogs je Auftrag und Laufwerk. |
| General / Drives | Stationsname, Protokollaufbewahrung und überwachte Laufwerke. Temporäre ISO-Laufwerke werden separat verwaltet. |
| Destinations | Zielvorlagen, Videoverfahren, Filmerkennung, Mindestlänge, unabhängige Profile für 2D und 3D, Testdauer und SBS-Suffixe. |
| Audio CDs | Format, Encoderparameter, Testsignal, Durchläufe, Laufwerksgeschwindigkeiten, Metadaten und Cover. |
| Automation | Kopier- und Encode-Limits, Wiederholungen, Stillstand, ISO-Reader, Größentoleranz, Aufbewahrung und Auswurf. |
| Network & power | Bindung, Hosts, Proxy, Zugriffskontrolle, Herunterfahren und Neustart. |
| Tools & processes | Verfügbarkeit und Versionen, Reparatur und optionale lokale Programme. |
| System | Windows, RipStation, ausgeführtes Ruby mit Pfad und Architektur, Installer-Ruby, Puma, Encoderprüfungen und Ruby-Konsole seit Start. Automatisches Scrollen ist abschaltbar. |
| Backup & Restore / Updates | Sicherung, Importvorschau, App- und Ruby-Updates. |

Die Kopfzeile aktualisiert CPU, RAM und GPU-Auslastung ungefähr alle zwei Sekunden. **System** zeigt, welche Encoder die aktuelle Sitzung tatsächlich verwenden kann. Ein fehlender Messwert bedeutet keine gemessenen 0 %. Der Konsolenausschnitt ersetzt kein Joblog.

## Einstellungen im Code finden

[Settings und DEFAULTS](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/store.rb) bestimmen die erlaubten Felder und Werte. Die GUI lädt den validierten Stand und speichert eine vollständige Konfiguration. Die Tabelle dient zum Lesen von Backups und zur Fehlersuche. Für Änderungen im Betrieb die GUI verwenden.

| Felder in `config/settings.json` | Bedeutung |
| --- | --- |
| `name`, `drives`, `retention` | Name mit 1–50 Zeichen, eindeutige Großbuchstaben A–Z, 1–365 Tage Logaufbewahrung |
| `paths`, `video_formats` | Verzeichnisse je Medientyp und Ausgabe, Verfahren je Videoart. Ein ausdrücklich geleertes Ziel sperrt diese Ausgabe. |
| `movie_naming` | `off`, `local`, `imdb` (Vorgabe), `tmdb` oder `tmdb_imdb`. Der Token liegt separat. |
| `min_minutes`, `uhd_stage_playlist` | Mindestlänge für vollständige Titel, optionales temporäres Vorbereiten bei separaten UHD-Ebenen |
| `video2d_*`, `bd3d_*` | Unabhängige Felder für Encoder, Codec, Qualitätsstufe, Preset, Qualitätswerte, QSV-Kompatibilität, Speicherlimit, Testmodus und Testdauer. Zahlenwert bei **Custom** von 1 bis 51. |
| `sbs`, `bd3d_half_suffix`, `bd3d_suffix` | `half` oder `full`, Kennzeichen für Half bzw. Full SBS vor der Dateiendung |
| `format`, `audio_options`, `audio_metadata` | Audioformat, Encoderparameter pro Format, Onlinesuche für Albumdaten und Cover |
| `audio_passes`, `audio_always`, `audio_speeds`, `audio_speed_methods` | Lesemodus, Gesamtzahl und Geschwindigkeitsvorgaben pro Laufwerk. Methoden `auto`, `standard` oder `streaming`. |
| `max_copy_jobs`, `max_encode_jobs`, `retries`, `timeout` | Gleichzeitige Aufträge je Klasse, 0–10 zusätzliche Versuche, 10–3.600 Sekunden Stillstand |
| `iso_reader`, `accept_short_iso`, `iso_min_percent` | `windows` oder `dd`, Toleranzschalter und prozentuale Untergrenze |
| `keep_failed_iso`, `keep_partial`, `eject_success`, `eject_error` | Fehlgeschlagene Bilder, sonstige Teilergebnisse und Auswurfregeln getrennt steuern |
| `lan`, `hosts`, `port`, `trusted_proxies`, `login_whitelist` | LAN, Hostnamen, Port 1.024–65.535, Proxy-Vertrauen und Sperrausnahmen |
| `power`, `force_if_locked`, `monitored_processes` | Freigabe der Stromsteuerung, Sonderfall Windows-Sperre und überwachte Programme |
| `update_mode`, `update_source` | `off` oder `notify`, automatische Quelle `release`, `prerelease` oder `main` |

Nur lokal änderbar sind `lan`, `hosts`, `port`, `trusted_proxies`, `power`, `force_if_locked` und `movie_naming`. Diese Liste gilt auch bei Remote-Importen. Zusätzlich existieren gesonderte lokale Aktionen wie das Setzen des TMDB-Tokens.

## Start, Werkzeuge und eigene Skripte

[install/manage.ps1](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/install/manage.ps1) verwaltet die Aufgabe, [install/launch.ps1](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/install/launch.ps1) den Ruby-Prozess und die Übergabe bei Updates. [install/packages.json](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/install/packages.json) legt die geprüften Pakete fest. Die Windows-Laufzeit verwendet RubyInstaller x64 UCRT mit Ruby-ABI 4.0 und den mit der App gelieferten Puma-Komponenten.

[ToolRepair](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/tool_repair.rb) prüft beim Start im Hintergrund die installierten Werkzeuge. dd, CUETools, FFmpeg mit FFprobe, mkvmerge und MVCSource können direkt repariert werden. Für AviSynth+ und MakeMKV kann eine manuelle Installation nötig sein. Betroffene Aufträge warten auf laufende Reparaturen. **Setup ready** bedeutet, dass der Installer bereitliegt. Fehler und fehlende Downloads stehen im Stationslog.

Nach Abschluss der Start-Reparaturen prüft `finish_startup`, ob alle Werkzeuge installiert sind. Erst dann laufen `after_tools_ready` und anschließend die lokalen Startskripte. Der eingebaute Hook ist im aktuellen Stand belegt. Bei einer fehlenden Installation nach der Nachinstallation die Station neu starten. Die Skripte sind keine garantierte Sperre vor dem Start aller Jobs.

- Nur vertrauenswürdige, reguläre `.rb`-Dateien direkt unter [scripts/after_tools_ready/](https://github.com/chackl1990/ripstation/tree/2b284733a7dde264b045d3b29cf1b8c6366f713b/scripts/after_tools_ready) ablegen. Die Dateien werden von Git ignoriert. Separat sichern und Schreibrechte begrenzen.
- Alphabetische Reihenfolge ohne Beachtung der Großschreibung, beispielsweise `01_check.rb` vor `10_prepare.rb`. Je Skript ein eigener Ruby-Prozess unter dem Stationskonto, Arbeitsverzeichnis ist die Installation. `__dir__` bezeichnet den Skriptordner.
- `puts` und `info` melden Informationen, `warn` eine Warnung, `error` einen Fehler und `debug` Details. `error` allein beendet das Skript nicht. Eine unbehandelte Ausnahme oder ein fehlerhafter Exit wird mit Dateiname, Status und verfügbarer Diagnose protokolliert. Das nächste Skript kann weiterlaufen. Keine Zugangsdaten protokollieren.

**Tools & processes** kann bis zu 32 lokale Programme per vollständigem EXE-Pfad überwachen. **Choose process** zeigt die Sitzung der Station. **Browse** wählt eine lokale Datei auf diesem PC aus, auch bei Fernzugriff. Argumente werden separat gespeichert und sind im Export sichtbar. UNC- und Netzlaufwerk-EXEs sind ausgeschlossen. Ein angemeldeter Admin kann damit Programme unter dem Stationskonto starten. Diesen Zugang nur vertrauenswürdigen Personen geben.

**Enable** macht den Eintrag sichtbar. **On/Off** in der Kopfzeile speichert den gewünschten Laufzustand. Ein fehlendes, eingeschaltetes Programm wird beim Start und bei Kontrollen erneut gestartet. Prüfung ungefähr alle fünf Sekunden, nach drei Versuchen längere Pause. Bei **Off** oder Deaktivieren kann auch ein zuvor manuell gestartetes Programm beendet werden, nach fünf Sekunden gegebenenfalls erzwungen. Ein Ausfall erzeugt eine Warnung und hält den Rip nicht an.

---

← [Auftrag und Grenzen](grundlagen.md) · [Übersicht](../projektgedaechtnis.md) · [Quellen und Aufträge](auftraege.md) →

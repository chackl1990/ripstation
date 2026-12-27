---
aliases:
  - Backup
  - Wiederherstellung
  - Updates
tags:
  - ripstation/betrieb
---
# Wartung

[Startseite](../README.md) · [Projektgedächtnis](../projektgedaechtnis.md)

Vor einem Umzug die [gespeicherten Dateien](dateien.md) mit dem Umfang des Exports vergleichen. [Anmeldedaten und Zugriffssperren](netzwerk.md) erfordern besondere Aufmerksamkeit.

## Sicherung und Wiederherstellung

**Settings → Backup & Restore → Export JSON** sichert Einstellungen. History und Betriebslogs können unabhängig hinzugefügt werden. Nicht enthalten sind Medien, Warteschlange, NAS-Lesezeichen, Windows-Anmeldedaten, Admin-Passwort, Sitzungen, Anmeldeversuche, Sperrdatei, Login-Log, TMDB-Token und eigene Skripte. Die Whitelist und vertrauenswürdige Proxys gehören dagegen zu den Einstellungen. Für einen PC-Umzug die zusätzlich benötigten Daten getrennt sichern.

Im Leerlauf **Preview changes** öffnen. Besonders EXE-Pfade und Argumente prüfen, weil ein Import Programme starten oder stoppen kann. Die Vorschau verfällt nach zehn Minuten oder bei relevanten Änderungen. Nach Bestätigung ersetzt jeder enthaltene Bereich den bisherigen Bestand. Ausgelassene Bereiche bleiben erhalten. Ein Remote-Import bewahrt lokal geschützte Optionen. Bei Bedarf `backups/before-import.json` wie ein normales Backup prüfen und importieren. Nach Listener-Änderungen neu starten.

## Drei getrennte Updatewege

| Ziel | Ablauf |
| --- | --- |
| Anwendung | **Settings → Updates** prüft standardmäßig beim Start und alle 24 Stunden das neueste Release und benachrichtigt. Alternativ Vorabversionen, `main` oder automatische Prüfung aus. **Custom release** ist manuell. Installation immer bestätigen. |
| Ruby | **Check Ruby version** vergleicht mit einer stabilen x64-RubyInstaller-Version. **Update Ruby** bereitet die passende Laufzeit mit Abhängigkeiten vor. Die von Puma unterstützte Ruby-ABI beachten. |
| Werkzeuge | Fehlende Komponenten über **Tools & processes**, umfassende Aktualisierung über `install\update.bat`. Die App-Aktualisierung ersetzt keine vollständige Toolinstallation. |

**Verteilung der Dokumentation.** [package.ps1](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/install/package.ps1) nimmt den vollständigen Ordner `docs/` ins Installations-ZIP auf. Der App-Updater übernimmt aus diesem Ordner derzeit nur `network-login.md`. Deshalb für dieses Projektgedächtnis und die UHD-Anleitung den Stand im Repository oder im vollständigen Paket prüfen.

Ein Update wartet auf Leerlauf und hält neue Aufträge zurück. Der Launcher prüft das Paket, sichert den alten Stand, wechselt die Dateien und prüft den Neustart. Bei fehlgeschlagenem Start ist ein Rollback vorgesehen. [install/updates.ps1](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/install/updates.ps1) und [install/ruby-update.ps1](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/install/ruby-update.ps1) regeln die Übergabe. Nach einem Neustart ohne gemerkte Sitzung erneut anmelden.

Für öffentliche Releases erwartet der Updater ein passendes Tag, `RipStation.zip` und einen SHA-256-Digest. Für `main` muss der aktuelle Commit die Ruby- und Windows-Prüfungen sowie die ZIP-Verifikation bestanden haben. Der Status `ripstation/main-zip` gehört zum konkreten Commit. Bei einem neuen, noch ungeprüften Stand warten. Eine Änderung am generierten ZIP kann eine erneute Prüfung desselben Commits erforderlich machen.

Bei manueller Aktualisierung alle Jobs beenden, `stop.bat` ausführen, lokale Daten sichern, App-Dateien aktualisieren und mit `start.bat` starten. `install\remove.bat` entfernt die Aufgabe. Die optionalen Löschschritte für Werkzeuge und lokale Daten getrennt prüfen. Ziele auf dem NAS bleiben bestehen.

---

← [Dateien](dateien.md) · [Übersicht](../projektgedaechtnis.md) · [Fehlersuche](fehlersuche.md) →

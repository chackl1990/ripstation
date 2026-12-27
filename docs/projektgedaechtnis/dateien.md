---
aliases:
  - Dateipfade
  - Konfigurationsdateien
tags:
  - ripstation/technik
---
# Dateien

[Startseite](../README.md) · [Projektgedächtnis](../projektgedaechtnis.md)

Alle relativen Pfade beziehen sich auf die Installation. Die Simulation verwendet ein eigenes Verzeichnis `demo/`. Einstellungen und Datensätze sind lokale Dateien. Die erzeugten Medien liegen an den konfigurierten Zielen.

| Pfad | Inhalt und Lebensdauer |
| --- | --- |
| `VERSION`, `app/update-source.json` | Produktversion und, wenn vorhanden, Herkunft des installierten Updates |
| `config/settings.json` | Validierte Einstellungen, Pfade, Prozessargumente, Whitelist und vertrauenswürdige Proxys |
| `config/admin.json`, `config/sessions.json` | Passwortverifier und getrennte Verifier gemerkter Sitzungen |
| `config/login-attempts.json` | Fehlversuche sowie manuelle und automatische Sperren, unabhängig vom Login-Log |
| `config/nas.json` | Servernamen und Aliasse. SMB-Zugangsdaten liegen bei Windows. |
| `config/tmdb.token` | Optionaler TMDB-Lesetoken im Klartext. Dateirechte auf das Stationskonto beschränken. |
| `data/iso-jobs.json` | [Batch-Liste](auftraege.md), Optionen, Pfade und Laufzustand |
| `data/history.jsonl` | Abschlussdatensätze einschließlich vorhandener Berichte. Grundlage der Zähler. |
| `data/updates.json` | Letzte 25 Updateereignisse |
| `logs/YYYY-MM-DD.jsonl`, `logs/login-YYYY-MM-DD.jsonl` | Getrennte tägliche Betriebs- und Anmeldeereignisse |
| `logs/job-<Quelle>-<ID>.txt` | [Textlog je Rip](fehlersuche.md), gemeinsam für alle Titel des Auftrags |
| `logs/launcher.log`, `logs/startup.log`, `logs/stdout.log` | Launcher, Startfehler und Konsolenausgabe |
| `backups/before-import.json` | Rücksicherung vor dem letzten Import. Der nächste Import ersetzt diese Kopie. |
| `runtime/`, `tools/`, `.releases/` | Lokale Laufzeit, Werkzeuge, gesicherte Vorgängerversionen |
| `tmp/` | Laufende Sperre, Listener-Port, Stoppsignal und Updateübergabe. Nicht bei laufender Station bereinigen. |
| `scripts/after_tools_ready/` | [Eigene lokale Ruby-Skripte](betrieb.md), getrennt von den ausgelieferten App-Dateien |
| `*.partial` im Ziel | Arbeitsdateien oder Wiederherstellungsverzeichnisse. Vor Bereinigung Log und Inhalt prüfen. |

Weder Zugangsdaten noch lokale Laufzeitdaten, Medien oder Joblogs in das Repository aufnehmen. Vor Weitergabe von Diagnosen Namen, Benutzerdaten, interne Hosts und UNC-Pfade prüfen.

---

← [API](api.md) · [Übersicht](../projektgedaechtnis.md) · [Wartung](wartung.md) →

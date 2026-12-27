---
aliases:
  - HTTP-Schnittstelle
  - API-Routen
tags:
  - ripstation/technik
---
# API

[Startseite](../README.md) · [Projektgedächtnis](../projektgedaechtnis.md)

Die API ist eine interne Schnittstelle der Weboberfläche. Feldnamen, erlaubte Schlüssel und Fehlerantworten sind in [web.rb](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/web.rb) und den zugehörigen Klassen definiert. Alle folgenden Pfade beginnen mit `/api/`. Abgesehen von der Ersteinrichtung, Anmeldung und zugehörigen Schlüsselausgabe ist eine gültige Sitzung erforderlich.

| Bereich | GET | POST |
| --- | --- | --- |
| [Konto und Sperren](netzwerk.md) | `secret-key`, `admin/blocked`, `admin/logins` | `setup`, `login`, `logout`, `admin/block`, `admin/unblock`, `admin/whitelist-login` |
| Station | `status`, `usage`, `system`, `settings`, `processes` | `settings`, `action`, `process`, `tools/repair`, `tmdb` |
| Quellen | `smb/discover` | `files/browse`, `files/sources`, `files/check`, `files/mkdir`, `test`, `smb/connect`, `smb/bookmark` |
| [Images und Batch](auftraege.md) | `jobs`, `jobs/drives` | `jobs`, `iso/browse`, `iso/scan`, `iso/inspect`, `iso/mount`, `iso/eject` |
| Titel und Album | `album-choices/<id>`, `artwork/…` | `title`, `rename`, `movie-search`, `playlist`, `playlist/skip`, `album-choice`, `audio-choice`, `audio-test` |
| Ergebnisse | `history`, `logs`, `job-logs`, `job-logs/<key>`, `audio-reports/<id>`, `video-reports/<id>` | `records/delete` |
| [Wartung](wartung.md) | `updates` | `updates/check`, `updates/install`, `updates/cancel`, `backup/export`, `backup/preview`, `backup/import` |

POST benötigt ein JSON-Objekt, `Content-Type: application/json`, `X-RipStation: 1` und eine feste Inhaltslänge. Die Standardgrenze beträgt 32 KiB. Für Einstellungen gelten 512 KiB, für Jobs und größere Quellenauswahlen 4 MiB und für die Importvorschau 64 MiB. Doppelbelegungen von JSON-Schlüsseln und ungeeignete Cross-Origin-Anfragen werden abgewiesen. Die Einstellungen als vollständigen validierten Stand speichern. Bei geheimen Feldern die vorhandene Transportlogik wiederverwenden.

Beispiel für die Titelsteuerung mit den Werten aus `GET /api/status`. Der erste Aufruf ändert einen wartenden Titel, der zweite stoppt den gerade aktiven Titel. Beide Beispiele sind voneinander unabhängig.

| Aufruf | Beispiel für den JSON-Body |
| --- | --- |
| `POST /api/playlist` | `{"id":"0123456789abcdef01234567","name":"00002.mpls","selected":false}` |
| `POST /api/playlist/skip` | `{"id":"0123456789abcdef01234567","name":"00000.mpls"}` |

`GET /api/history` enthält Bericht-IDs statt der vollständigen Texte. Berichte bei Bedarf über die entsprechende Detailroute abrufen. Große Listen und Logs nicht in jedem Dashboard-Poll übertragen. Bei 401 die Sitzung prüfen, bei 403 Host und Anforderungskontext, bei 422 die Antwort mit dem konkreten Anwendungsfehler. Ein Hardlock kann die Verbindung vor einer HTTP-Antwort schließen.

---

← [Architektur](architektur.md) · [Übersicht](../projektgedaechtnis.md) · [Dateien](dateien.md) →

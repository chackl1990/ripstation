# RipStation – Projektgedächtnis

**Stand** · 0.0.1 ALFA · Codebasis [2b28473](https://github.com/chackl1990/ripstation/commit/2b28473) · Windows 11 x64

Dieses Projektgedächtnis führt durch Betrieb, Implementierung und Fehlersuche. Die englischen Bezeichnungen entsprechen der Oberfläche. Die [README mit Screenshots](../README.md) erklärt einzelne Dialoge. Für verbindliche Nutzungsregeln gilt die [Lizenz](../LICENSE). Der Commit oben benennt den geprüften Funktionsstand, die Versionsnummer allein unterscheidet die ALFA-Builds nicht.

**Schnelleinstieg** · [Station einrichten](projektgedaechtnis/betrieb.md#erstinstallation) · [Jobs planen](projektgedaechtnis/auftraege.md#einzel-iso-und-warteschlange) · [Fehler eingrenzen](projektgedaechtnis/fehlersuche.md) · [Tests finden](projektgedaechtnis/entwicklung.md#welche-prüfung-gehört-zu-welcher-änderung)

## Einrichtung und Nutzung

| Bereich | Inhalt |
| --- | --- |
| <a id="auftrag-und-grenzen"></a>[Auftrag und Grenzen](projektgedaechtnis/grundlagen.md) | Projektidee, Nutzungsregeln, Lizenz und Umgang mit Originalen |
| <a id="betrieb"></a><a id="erstinstallation"></a><a id="oberfläche-und-einstellungen"></a><a id="einstellungen-im-code-finden"></a><a id="start-werkzeuge-und-eigene-skripte"></a>[Betrieb](projektgedaechtnis/betrieb.md) | Erstinstallation, Oberfläche, Einstellungen, Werkzeuge, Startskripte und Prozesse |
| <a id="quellen-und-aufträge"></a><a id="von-der-disc-zum-auftrag"></a><a id="einzel-iso-und-warteschlange"></a><a id="ressourcen-und-änderungen-im-laufenden-betrieb"></a>[Quellen und Aufträge](projektgedaechtnis/auftraege.md) | Disc-Erkennung, ISO-Mounts, Batch-Jobs, Parallelität und Restzeit |
| <a id="ausgabe"></a>[Ausgabe](projektgedaechtnis/ausgabe.md) | NAS und SMB, Zielvorlagen, Filmerkennung, Dateinamen und Arbeitsordner |

## Medien archivieren

| Bereich | Inhalt |
| --- | --- |
| <a id="iso"></a>[ISO](projektgedaechtnis/iso.md) | Windows Reader, dd, Netzwerkfehler, Wiederaufnahme und Größenprüfung |
| <a id="video"></a><a id="welches-verfahren-liest-was"></a><a id="auswahl-laufzeit-und-dateinamen"></a><a id="direct-ffmpeg-und-uhd"></a><a id="zwei-verschiedene-arten-der-wiederherstellung"></a><a id="2d--3d--und-hardwareprofile"></a><a id="videobericht-lesen"></a>[Video](projektgedaechtnis/video.md) | MakeMKV, MKVToolNix Direct, FFmpeg, Playlists, UHD, 3D, GPU und Synchronitätsprüfung |
| <a id="audio"></a><a id="entscheidung-über-die-endgültige-wav"></a><a id="format-tags-und-ablage"></a><a id="encodervergleich"></a>[Audio](projektgedaechtnis/audio.md) | Mehrfachlesen, Bitvergleich, AccurateRip, CTDB, Tags, Cover und Encodervergleich |

## Zugriff und Technik

| Bereich | Inhalt |
| --- | --- |
| <a id="netzwerk-und-anmeldung"></a><a id="herunterfahren"></a>[Netzwerk und Anmeldung](projektgedaechtnis/netzwerk.md) | Admin-Konto, Proxy, IP-Regeln, Passwort-Reset und Herunterfahren |
| <a id="architektur"></a><a id="verantwortlichkeiten"></a><a id="ablauf-eines-rips-im-code"></a>[Architektur](projektgedaechtnis/architektur.md) | Zuständigkeiten der Module und Ablauf eines Rips im Code |
| <a id="api"></a>[API](projektgedaechtnis/api.md) | HTTP-Routen, Zugriff, Eingabegrenzen und Beispiele zur Titelsteuerung |
| <a id="dateien"></a>[Dateien](projektgedaechtnis/dateien.md) | Verzeichnisse für Konfiguration, History, Protokolle und temporäre Daten |

## Wartung und Weiterentwicklung

| Bereich | Inhalt |
| --- | --- |
| <a id="wartung"></a><a id="sicherung-und-wiederherstellung"></a><a id="drei-getrennte-updatewege"></a>[Wartung](projektgedaechtnis/wartung.md) | Backup, Wiederherstellung, Updates, Rollback und Deinstallation |
| <a id="fehlersuche"></a>[Fehlersuche](projektgedaechtnis/fehlersuche.md) | Symptome, nächste Prüfschritte, Joblogs und Zähler |
| <a id="entwicklung-und-tests"></a><a id="simulation-starten"></a><a id="welche-prüfung-gehört-zu-welcher-änderung"></a><a id="regeln-für-die-nächste-änderung"></a>[Entwicklung und Tests](projektgedaechtnis/entwicklung.md) | Simulation, Testauswahl, Build und Änderungen am Projekt |
| <a id="offene-prüfungen"></a>[Offene Prüfungen](projektgedaechtnis/pruefstand.md) | Getestete Funktionen, ausstehende Praxisprüfungen und bekannte Unsicherheiten |

## Ergänzende Anleitungen auf Englisch

[Netzwerk und Login](network-login.md) · [Dolby Vision auf UHD-Blu-rays](uhd-dolby-vision.md)

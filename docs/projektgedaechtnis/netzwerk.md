---
aliases:
  - Netzwerk und Anmeldung
  - Herunterfahren
  - Admin-Passwort
tags:
  - ripstation/betrieb/netzwerk
---
# Netzwerk und Anmeldung

[Startseite](../README.md) · [Projektgedächtnis](../projektgedaechtnis.md)

Es gibt ein gemeinsames Admin-Konto mit Zugriff auf Oberfläche und [API](api.md). Ein Admin kann im Rahmen der Windows-Rechte Dateien durchsuchen, Ziele ändern, Prozesse steuern und bei Freigabe den Rechner ausschalten. Deshalb nur auf vertrauenswürdige Geräte und Benutzer beschränken. Die [Netzwerkdokumentation](../network-login.md) enthält Regelbeispiele und die Wiederherstellung im Detail.

- Die Ersteinrichtung erfordert direkten lokalen Zugriff und mindestens zwölf Zeichen. [Admin](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/admin.rb) speichert ein zufälliges Salt und einen PBKDF2-HMAC-SHA256-Hash mit 600.000 Iterationen. Normale Sitzungen gelten höchstens zwölf Stunden und überleben den Serverneustart nicht. **Stay signed in** erlaubt bis zu 90 Tage Inaktivität. Abmelden widerruft die aktuelle Sitzung. Rips laufen weiter.
- Standard ist Loopback. Die LAN-Option bindet den Listener an IPv4. Hosts und Port am Stations-PC setzen und den Server danach neu starten. Zusätzliche Hostnamen für den tatsächlich verwendeten Proxy aufnehmen. Firewall auf die benötigten Netze begrenzen.
- Der Proxy sollte extern HTTPS terminieren, den Host kontrolliert weiterreichen, `X-Forwarded-Proto` korrekt setzen und fremde Client-IP-Header am öffentlichen Eingang überschreiben. Nur die tatsächlichen Proxy-Adressen lokal als vertrauenswürdig eintragen. RipStation verfolgt `X-Forwarded-For` von rechts bis zum ersten unvertrauten Hop. Ohne diesen Header ist bei einem vertrauten Proxy `X-Real-IP` möglich. **Your client IP** und **Login log** vor dem Sperren prüfen.
- [SecretTransport](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/secret_transport.rb) und [secure.js](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/wwwroot/secure.js) verschlüsseln Einrichtung, Login, SMB-Anmeldung und TMDB-Token sowohl über HTTP als auch über HTTPS mit kurzlebigen, zweckgebundenen Schlüsseln. Das schützt weder die gesamte HTTP-Sitzung noch die Herkunft des ausgelieferten JavaScripts. Für Fernzugriff HTTPS verwenden.
- **Soft lock** folgt nach fünf aufeinanderfolgenden Fehlversuchen pro Client-IP oder manuell. Ein erfolgreicher Login vor der Grenze setzt den Zähler zurück. Falsche Anmeldungen und gesperrte Anmeldungen erhalten nach fünf Sekunden die gleiche Ablehnung, auch bei richtigem Passwort unter Softlock.
- **Hard lock** wird nur manuell gesetzt. Direkte Verbindungen können vor HTTP abgewiesen werden. Hinter einem Proxy ist die Client-Adresse erst mit den Headern bekannt. Dort wird der betroffene Zugriff verworfen. Beide Sperren bleiben bis zur Freigabe über Neustarts erhalten.
- Priorität ist Whitelist vor Hardlock vor Softlock. Whitelisting ersetzt kein Passwort und entfernt gespeicherte Sperren nicht. Jeder angemeldete Admin kann die Whitelist auch aus der Ferne bearbeiten. Einzel-IP (etwa `10.0.0.1`), CIDR (`10.0.0.1/24` für das gesamte Netz), Bereich (`10.0.0.1-10.0.0.12`) und DNS-Name sind möglich. DNS verwendet die kürzeste TTL mit mindestens 60 Sekunden. Aus dem Login-Log lassen sich Regeln direkt übernehmen.
- Bei vergessenem Passwort `config/admin.json` am Stations-PC entfernen und lokal neu einrichten. Alte Sitzungen verlieren ihre Gültigkeit. Ein IP-Lock ist ein getrennter Zustand. Wenn alle Admins ausgesperrt sind, zuerst eine zulässige Adresse nutzen. Die lokale Notfallprozedur steht unter [Recovery](../network-login.md#recovery).

## Herunterfahren

**Settings → Network & power** erlaubt lokal die Freigabe von Shutdown und Neustart. Standardmäßig ist diese Steuerung aus. Ein Neustart der Anwendung über den Launcher unterscheidet sich vom Neustart des PCs. **Shut down after current jobs** hält neue Arbeit zurück und wartet auf die aktuell aktive Arbeit, auch wenn sie mit Fehler endet. Eine offene Audioentscheidung kann das Warten verlängern.

Nach Freigabe versucht die Station zuerst die normale Windows-Aktion. Die separat schaltbare Option **Force shutdown or restart if Windows is locked** ist standardmäßig an. Nur Windows-Fehler 1271 oder Exit 247 mit der expliziten Diagnose `(1271)` führen zu genau einem protokollierten Versuch mit `/f`. Dieser kann ungespeicherte Daten anderer Programme verwerfen. Ein anderer Exit 247 reicht nicht. Bei Exit 5 oder 1314 die gemeldete Sitzung und `SeShutdownPrivilege` im Stationskonto prüfen. Ein vorhandenes, derzeit deaktiviertes Recht kann normal sein.

---

← [Audio](audio.md) · [Übersicht](../projektgedaechtnis.md) · [Architektur](architektur.md) →

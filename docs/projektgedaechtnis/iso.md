---
aliases:
  - ISO-Abbild
  - Windows Reader
  - Größenprüfung
tags:
  - ripstation/medien/iso
---
# ISO

[Startseite](../README.md) · [Projektgedächtnis](../projektgedaechtnis.md)

Der [Windows Reader](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/windows_iso_reader.rb) ist die Vorgabe. Er liest in 1-MiB-Blöcken mit 2.048-Byte-Sektoren. Alternativ lässt sich dd wählen. Die Entscheidung über Veröffentlichung, Wiederaufnahme und Dateigröße liegt in [Task](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/rip.rb). [Audio-CDs](audio.md) durchlaufen einen anderen Pfad.

1. Die Station ermittelt die erwartete Bytegröße und legt im Ziel eine eigene Teil-Datei an. Für [UNC-Ziele](ausgabe.md) schreiben beide Reader direkt in Abschnitten von 512 MiB. Ein Abschnitt gilt erst nach erfolgreichem Abschluss und Flush als bestätigt.
2. Vor dem nächsten Netzabschnitt und vor Veröffentlichung die Disc-Identität prüfen. Bei unklarer Antwort nach jeweils fünf Sekunden erneut prüfen. Drei aufeinanderfolgende Fehlschläge beenden den Vorgang. Ein bestätigter Wechsel darf keine Fortsetzung auf dem anderen Medium auslösen.
3. Bei Verbindungsverlust Freigabe abwarten, Quelle und Teillänge prüfen und den unbestätigten Abschnitt wiederholen. **Additional attempts** zählt je Abschnitt. Der Kontrollpunkt gilt nur für den laufenden Auftrag. Nach Neustart oder manuellem Wiederholen wird eine neue Datei begonnen.
4. Eine exakte Größe bei erfolgreichem Reader ist der Normalfall. Die standardmäßig aktive Toleranz akzeptiert auch ein sauberes Leseende **streng oberhalb** von `iso_min_percent`, standardmäßig 95 %. Einstellbereich 1–99,99 %. Genau 95 % scheitert bei Vorgabe 95. Deaktivieren verlangt exakte Größe. Die Toleranz greift erst nach dem Leseende und entschuldigt keinen Reader-Fehler, widersprüchliche Bytezahl oder eine zu große Datei.

**Beispiel für eine Größenwarnung**

6.840.147.968 von 6.840.150.016 Bytes sind ein Sektor zu wenig. Die Anzeige kann gerundet 100 % melden. Die Entscheidung benutzt Bytes. Eine akzeptierte kurze ISO bleibt ungepolstert und erhält eine Größenwarnung. Abspielbarkeit beweist keine vollständige Kopie.

**Keep failed ISO files** erhält fehlgeschlagene Bilder als `<Name>.iso.<ID>.partial`. **Keep incomplete files for inspection** ist die allgemeine Option, auch für abgebrochene Arbeiten. Beide sind anfangs aus. Leere Reservierungen können entfernt werden. Bei einem Fehler den tatsächlich protokollierten Pfad prüfen.

---

← [Ausgabe](ausgabe.md) · [Übersicht](../projektgedaechtnis.md) · [Video](video.md) →

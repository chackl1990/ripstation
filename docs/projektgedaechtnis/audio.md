---
aliases:
  - Audio-CD
  - CTDB
  - AccurateRip
  - Bitvergleich
tags:
  - ripstation/medien/audio
---
# Audio

[Startseite](../README.md) · [Projektgedächtnis](../projektgedaechtnis.md)

Für die Wahl zwischen Bitmehrheit und CTDB zählt das Prüfergebnis. Die [Benennung des Albumordners](ausgabe.md) kannst du unabhängig davon ändern.

## Entscheidung über die endgültige WAV

[Audio](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/audio.rb) arbeitet im Ordner `Audio-<Laufwerk>-<ID>.partial` am eingestellten Ziel. Mehrere komplette WAVs, die kombinierte Datei, eine eventuelle Reparatur und konvertierte Tracks können gleichzeitig Platz benötigen.

1. Erster Durchlauf mit maximal angeforderter Geschwindigkeit. Standardmäßig liest CUETools im Secure-Modus. Ein vollständiger Treffer bei AccurateRip oder CTDB genügt, wenn kein Dienst einen Widerspruch und der Reader keine fehlgeschlagenen Sektoren meldet.
2. Sonst folgen insgesamt 3, 5 oder 7 Durchläufe, einschließlich des ersten. Vorgabe 5. **Always read multiple times** erzwingt alle Durchläufe im Burst-Modus ohne C2-Auswertung, selbst nach drei identischen Ergebnissen. Laufwerksinterne Korrekturen bleiben möglich.
3. Die Folgegeschwindigkeiten sind je Laufwerk konfigurierbar, standardmäßig 4×, 8×, 2×, 4×, 8×, 2×. **Requested speed** ist der Wunsch, **Drive response** die Antwort und **Average speed** die beobachtete Geschwindigkeit. Akzeptierte Befehle beweisen keine wirksame Begrenzung. Die automatische Steuerung kann unterschiedliche Laufwerksbefehle einsetzen.
4. Disc, Layout, Leseoffset und Samplezahl müssen übereinstimmen. [AudioWave](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/audio_wave.rb) wählt je Bitposition den häufiger gelesenen Wert. Null Unterschiede bedeuten, dass der Vergleich identische Daten fand. Ein wiederholbarer Lesefehler kann trotzdem unerkannt bleiben.
5. [CUETools-Prüfung](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/audio_verify.ps1) vergleicht die kombinierte WAV erneut mit Referenzen. AccurateRip liefert einen Vergleich. Eine eindeutige CTDB-Reparatur wird als getrennte Kopie geprüft. Wenn sich die verifizierte CTDB-Reparatur von der Bitmehrheit unterscheidet, wartet **Choose version** auf die Wahl zwischen Bitmehrheit und CTDB-Reparatur. **Decide later** oder Schließen des Browsers trifft keine Entscheidung. Andere Laufwerke können weiterarbeiten.
6. Ohne verifizierte Alternative wird die Mehrheits-WAV mit entsprechendem Prüfhinweis verwendet. Änderungen gegenüber Lauf 1 und Änderungen durch CTDB haben verschiedene Bezugsgrößen. Eine kleinere Zahl beweist keine bessere Aufnahme.

## Format, Tags und Ablage

| Art | Ausgabe | Wichtige Parameter |
| --- | --- | --- |
| Verlustfrei | WAV, AIFF, FLAC, ALAC, WavPack | WAV ist Standard. FLAC 0–12, ALAC 0–2, WavPack 0–3. Kompression verändert die gespeicherten Samples nicht. |
| Verlustbehaftet | MP3, AAC, Opus, Ogg Vorbis, WMA | MP3 variabel oder feste Bitrate, AAC und WMA mit Bitrate, Opus mit Bitrate und VBR-Modus, Vorbis mit Qualitätswert. |

[AudioEncoding](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/audio_encoding.rb) ist der gemeinsame Parameterkatalog für GUI, Speicherung und Test. [AudioTracks](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/audio_tracks.rb) erzeugt `NN - Artist - Title.ext`. Fehlende Interpreten fallen auf den Albuminterpreten oder `Unknown Artist` zurück. Eindeutige MusicBrainz-Disc-IDs und passende Tracklisten erlauben automatische Auswahl. Cover kommen aus dem Cover Art Archive. Die Suche sendet Metadaten, keine Audiosignale.

**Find album** oder **Change album** erlaubt die Auswahl bis zur Kodierung. Bei ungelösten Mehrdeutigkeiten bleiben CUETools-Tags erhalten. Das blockiert das Einlesen nicht. Cover und Tags werden je nach Format eingebettet. Den Bericht `AudioRipCorrectionReport.txt` mit den Extraktionsprotokollen im Albumordner und über **Audio report** prüfen.

Scheitert nur das finale Verschieben, wird nach fünf Sekunden ausschließlich dieser Schritt wiederholt. Nach Ausschöpfen der Versuche bleiben fertige Tracks unter `Audio-<Laufwerk>-<ID>.partial\tracks` erhalten, auch wenn die allgemeinen Teil-Dateien nicht aufbewahrt werden. Den im Log genannten Ordner prüfen, bevor eine CD nochmals gelesen wird.

## Encodervergleich

Das mitgelieferte [Referenzsignal](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/audio-reference.wav) besteht aus fünf Sekunden synthetischem Rauschen mit 44.100 Hz, 16 Bit, mono. Sein Frequenzprofil wurde aus dem zusammengefassten Spektrum von über 17.000 Songs abgeleitet. Die Station überprüft die Prüfsumme, dupliziert das Signal auf beide Kanäle und verwendet die aktuellen Encoderparameter.

[AudioComparison](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/audio_comparison.rb) richtet das dekodierte Signal samplegenau aus. **Bit-exact** wird vor der Pegelanpassung bestimmt. Für die interne Float64-Differenz gilt `Original − dekodiert × RMS(Original) / RMS(dekodiert)`. Beide Kanäle teilen sich einen über fünf Sekunden berechneten Faktor. Min/Max stammen aus 50 Fenstern zu 100 ms. Gesamt-RMS und Peak stehen in dBFS, der Signal-Fehler-Abstand in dB. [AudioSpectrum](https://github.com/chackl1990/ripstation/blob/2b284733a7dde264b045d3b29cf1b8c6366f713b/app/audio_spectrum.rb) zeigt Original und Differenz von 20 Hz bis 20 kHz logarithmisch in Zwölfteloktavbändern. Die Messung erlaubt einen reproduzierbaren Vergleich, keine allgemeine Hörbarkeitsaussage.

---

← [Video](video.md) · [Übersicht](../projektgedaechtnis.md) · [Netzwerk und Anmeldung](netzwerk.md) →

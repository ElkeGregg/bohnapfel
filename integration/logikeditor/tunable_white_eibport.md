# Farbtemperatur-Steuerung: Merkmale in leichter Sprache

Das Licht kann warm oder kalt sein. Warmes Licht hat einen niedrigen Kelvin-Wert (zum Beispiel 2000 K). Kaltes Licht hat einen hohen Kelvin-Wert (zum Beispiel 5600 K). Das Skript berechnet den passenden Kelvin-Wert. Dafür nutzt es verschiedene Eingänge.

## Die Eingänge und ihre Wirkung

**in1 – Sonnenaufgang aktiv**
Wenn dieser Eingang "an" wird, startet eine Rampe. Das Licht wird langsam wärmer zu kälter (Nacht-Wert zu Tages-Wert). Wenn der Treppenhaus-Zeitgeber nach 35 Minuten ausgeht, springt das Licht nicht vorzeitig zum Zielwert.

**in2 – Sonnenuntergang aktiv**
Wenn dieser Eingang "an" wird, startet ebenfalls eine Rampe. Das Licht wird langsam kälter zu wärmer (aktueller Wert zu Nacht-Wert). Wenn der Treppenhaus-Zeitgeber ausgeht, springt das Licht nicht vorzeitig zum Zielwert.

**in3 – Aktuelle Sekunde (0 bis 59)**
Zusammen mit Stunde (`in9`) und Minute (`in10`) gibt dieser Eingang die aktuelle Uhrzeit an. Das Skript berechnet daraus die verstrichene Rampenzeit. Die Rampe läuft dadurch auch dann zeitlich korrekt weiter, wenn ein Skriptaufruf oder eine Sekunde verpasst wird.

**in4 – Dauer in Minuten**
Dieser Eingang legt fest, wie lange eine Rampe dauert (eingestellt auf 35 Minuten). Eine längere Dauer macht die Änderung langsamer.

**in5 – Präsenz im Flur**
Wenn hier Bewegung erkannt wird, sendet das Skript sofort den aktuellen Kelvin-Wert. Das passiert sowohl für den zentralen Ausgang als auch für den Flur-Ausgang.

**in6 – Präsenz im Wohnzimmer**
Wenn hier Bewegung erkannt wird, sendet das Skript sofort den aktuellen Kelvin-Wert für den zentralen Ausgang.

**in7 – Sperren_AT_FLUR_BAD_KiZi (GA 1/6/0)**
Dieses Signal sperrt bzw. entsperrt die Präsenzmelder: `Ein` (1) sperrt, `Aus` (0) gibt frei. Es beeinflusst weder Sonnenaufgangs- noch Sonnenuntergangsrampen oder die automatische Tagesverlauf-Anpassung. Bei jeder Zustandsänderung sendet das Skript den aktuell gültigen Kelvin-Wert erneut über `out1` und `out2`; so wird insbesondere beim Aufheben der Sperre die Farbtemperatur synchronisiert.

**in8 – Wetter-Signal**
Dieser Eingang sagt dem Skript, wie das Wetter gerade ist (zum Beispiel "Clear" oder "Rain"). Bei klarem Wetter wird der Tages-Zielwert kälter (mehr Blauanteil). Bei Regen oder Gewitter wird der Tages-Zielwert wärmer.

**in9 – Aktuelle Stunde**
Dieser Eingang liefert die aktuelle Stunde. Zusammen mit Minute (`in10`) und Sekunde (`in3`) wird daraus die verstrichene Rampenzeit berechnet.

**in10 – Aktuelle Minute**
Dieser Eingang ergänzt Stunde und Sekunde zur aktuellen Uhrzeit.

**in11 – BadOEinAus (DPT 1.001, 1 Bit „Schalten“)**
Bei jeder Einschaltflanke sendet das Skript den aktuell gültigen Kelvin-Wert erneut über den globalen Ausgang out1. So erhält das Bad beim Einschalten auch dann die Farbtemperatur, wenn sich der Wert seit der letzten Ausgabe nicht geändert hat. Beim Ausschalten wird kein Wert gesendet. out2 bleibt ausschließlich für den Flur.

## Verhalten nach einem Deployment

Wenn das Skript nach dem Sonnenaufgang deployed wird, bestimmt es Tag oder Nacht anhand des saisonalen Tageslichtfensters und nicht mehr anhand eines festen Fensters von 08:00 bis 18:00 Uhr. Dadurch startet der spätere Sonnenuntergang vom aktuellen Tageswert und springt nicht auf den Nachtwert. Ist ein Sonnenaufgangs- oder Sonnenuntergangs-Timer beim ersten Lauf bereits aktiv, wird dieser ebenfalls als aktive Rampe übernommen.

**in12 – Präsenz im Atelier**
Wird wie die Präsenz im Flur und im Wohnzimmer ausgewertet.

**in13 – Szenennummer (GA 0/0/1)**
Wechselt die Szenennummer auf 6, 7, 8, 9, 10, 11 oder 12, sendet das Skript den aktuell gültigen Kelvin-Wert erneut über `out1`. Nur eine Änderung der Nummer löst aus; ein erneutes Telegramm mit derselben Szene sendet nichts. Andere Szenennummern, ungültige Werte und Lernbefehle (Wert ab 64) lösen nicht aus, merken sich aber die Nummer. Nach einem Deployment löst die erste empfangene Nummer nicht aus. `out2` bleibt unberührt. Die Liste steht in `SCENE_TRIGGER_NUMBERS`. Der Trigger funktioniert auch bei gleichzeitig aktiven `in1` und `in2`.

Die Nummern werden so ausgewertet, wie sie am Eingang ankommen (Busformat 0 bis 63). Zeigt ETS die Szenen 1-basiert an, ist die Busnummer um 1 kleiner.

## Auffrischung im Ruhezustand

Solange keine Rampe läuft, wird der Kelvin-Wert nur bei einer Änderung von mindestens 10 K gesendet. Nachts ändert sich der Wert nicht mehr. Lampen, die danach per Szene oder Taster eingeschaltet werden, behalten deshalb ihre eigene Farbe.

Darum sendet das Skript im Ruhezustand alle 60 Sekunden den aktuellen Wert erneut (`out1` und `out2`), sofern mindestens einer der Eingänge `in5`, `in6`, `in11` oder `in12` aktiv ist (ODER-Verknüpfung). Ist keiner aktiv, wird nichts gesendet. Die Auffrischung läuft nicht während einer Rampe. Das Intervall steht in `REFRESH_INTERVAL_SECONDS`. Das Sperrsignal `in7` unterdrückt diese Aktualisierung nicht.

Das Skript kennt den Zustand der einzelnen Räume nicht. Der Befehl geht an die zentralen Adressen. Lampen, die aus sind, ignorieren ihn. Räume ohne Melder in diesem Skript (zum Beispiel Kinderzimmer) werden nur mit erreicht, wenn irgendwo anders eine Präsenz aktiv ist. Hue-Szenen mit bewusst anderer Farbe werden dabei überschrieben.

## Die Ausgänge

- **out1:** Globale Farbtemperatur für Hue- und DALI-Lampen.
- **out2:** Farbtemperatur ausschließlich für den Flur; die Bad-Einschaltung verändert diesen Ausgang nicht.

## Wie wirken Stunde und Minute genau?

Aus Stunde und Minute berechnet das Skript, wie hoch die "Sonne" gerade steht. Am Morgen und am Abend ist der Wert niedrig (warmes Licht). Am Mittag ist der Wert hoch (kaltes Licht). Zusätzlich schaut das Skript auf das Datum im System, um die Jahreszeit zu berücksichtigen. Im Sommer ist der Tag länger und heller. Im Winter ist der Tag kürzer und dunkler.

## Zusammenfassung

| Eingang | Wirkung auf die Farbtemperatur |
|---|---|
| in1 | Startet Rampe zu Tages-Wert (wärmer → kälter) |
| in2 | Startet Rampe zu Nacht-Wert (kälter → wärmer) |
| in3 | Liefert die aktuelle Sekunde für die Rampenzeit |
| in4 | Bestimmt die Dauer der Rampe |
| in5 | Sendet sofort aktuellen Wert (Flur + zentral) |
| in6 | Sendet sofort aktuellen Wert (zentral) |
| in7 | Bei Sperrzustandsänderung aktuellen Kelvin-Wert erneut senden |
| in8 | Verschiebt den Tages-Zielwert je nach Wetter |
| in9 | Liefert die aktuelle Stunde |
| in10 | Liefert die aktuelle Minute |
| in11 | Sendet bei Bad EIN den aktuellen Kelvin-Wert erneut über out1 |
| in13 | Sendet bei Wechsel auf Szene 6 bis 12 den aktuellen Kelvin-Wert über out1 |

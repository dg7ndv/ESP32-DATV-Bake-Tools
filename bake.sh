#!/bin/bash
# Ein Befehl fuer alles rund um die Stand-alone-Bake auf dem ESP32-C3 (ok1cdj-Firmware).
#
#   ./bake.sh BEFEHL [Argumente]
#
# Bake schalten
#   an                     Bake ein (C3 neu starten)                         Achtung: sendet
#   aus                    Bake aus bis zum naechsten Reset, der Loop bleibt im C3
#   status                 an / aus / kein Loop / Download-Modus (pausiert die Bake 5 s)
#   reset                  C3 sauber neu starten, auch aus dem Download-Modus
#
# Loop aendern (baut neu, schreibt in den C3, Bake laeuft danach; je rund 1,5 Minuten)
#   freq MHz               Frequenz 2300..2450 mit Dezimalpunkt, z. B. 2344.826
#   pegel AMP              Pegel 1..480: 300 = 0 dB, 13 = -27 dB, ueber ~430 komprimiert der Ausgang
#   sr BAUD                Symbolrate: 40000 50000 100000 125000 250000 333333 (mehr geht aus dem Flash nicht)
#   fec RATE               QPSK-Coderate, z. B. 1/2 2/3 3/4 5/6
#   video DATEI [START]    anderes Video, optional Startzeit in s
#   aendern OPTIONEN       mehreres auf einmal, Optionen wie bei "neu", z. B. aendern -f 2345 -a 300
#   neu [OPTIONEN]         Loop ganz neu aus den Standardwerten bauen (./bake.sh neu -h zeigt die Optionen)
#   aktuell                Parameter des Loops, der zuletzt mit diesem Befehl geschrieben wurde
#
# Fertige Loops
#   loops                  vorhandene Loop-Dateien auflisten
#   schreiben DATEI        Loop-Datei in den C3 schreiben
#   loeschen               Loop aus dem C3 loeschen: sendet auch nach dem Einschalten nicht mehr
#
# Abfragen (die Bake ist danach aus; mit -a davor laeuft sie wieder an: ./bake.sh -a heap)
#   info                   Firmware-Version, gespeicherter Loop
#   heap                   freier Speicher
#   pa [0|1]               PA-Enable (GPIO3) abfragen / fuer die naechste Aussendung setzen
#   bdc [...]              Traeger-Kalibrierung: ohne Argument anzeigen, LIST, GET f, i q, SAVE, PUT f i q, RESET, TEST on|off
#   befehl TEXT            beliebigen Textbefehl an den C3 schicken
#
# Firmware (sichert vorher den ganzen Flash nach sicherung/; Einstellungen und Loop bleiben; fragt nach)
#   firmware [-n] DATEI    Gesamtabbild fuer 0x0 schreiben (-n nur pruefen)   Achtung: sendet danach
#   sichern                ganzen Flash (4 MB) sichern; der C3 startet danach neu, die Bake laeuft wieder
#   zurueck SICHERUNG      Sicherung komplett zurueckschreiben                Achtung: sendet danach
#
# Testaussendung ohne Loop (Achtung: sendet; -t SEK = so lange auf die Antwort warten)
#   qpskt|psk8t|a16t|a32t [-t SEK] f_MHz baud sps [amp [sekunden [if [target]]]]
#
# Beispiele
#   ./bake.sh status
#   ./bake.sh aus
#   ./bake.sh an
#   ./bake.sh freq 2344.826
#   ./bake.sh pegel 300
#   ./bake.sh aendern -f 2403.75 -a 300 -b 125000 -r 2/3
#   ./bake.sh -a heap
#   ./bake.sh qpskt -t 11 2345 333333 16 100 8 0 0
HIER=$(cd "$(dirname "$0")" && pwd)
CONF="$HIER/loops/aktuell.conf"

hilfe() { sed -n '2,/^HIER=/p' "$0" | sed '$d; s/^# \{0,1\}//'; }

aendern() {                                                   # gemerkte Parameter, danach die neuen: die spaeteren gelten
    [ -f "$CONF" ] || { echo "Noch keine Parameter gemerkt ($CONF): einmal ./bake.sh neu ... ausfuehren." >&2; exit 1; }
    source "$CONF"
    exec "$HIER/bake_neu.sh" -f "$FREQ" -a "$AMP" -b "$BAUD" -r "$RATE" -F "$FRAME" -v "$VIDEO" -s "$START" -t "$SEK" -c "$CALL" "$@"
}

brauche() { [ -n "$2" ] || { echo "Aufruf: ./bake.sh $1   (./bake.sh hilfe)" >&2; exit 1; }; }

AN=()
[ "$1" = -a ] && { AN=(-a); shift; }
CMD=$1
[ $# -gt 0 ] && shift

case $CMD in
    an)         exec "$HIER/bake_an.sh" ;;
    aus)        exec "$HIER/bake_aus.sh" ;;
    status)     exec "$HIER/bake_status.sh" ;;
    reset)      exec "$HIER/c3_reset.sh" ;;
    freq)       brauche "freq MHz" "$1"; aendern -f "$1" ;;
    pegel|amp)  brauche "pegel AMP" "$1"; aendern -a "$1" ;;
    sr|baud)    brauche "sr BAUD" "$1"; source "$CONF" 2>/dev/null
                # die Frame-Groesse folgt der Symbolrate wie bei "neu"
                [ "$1" -ge 250000 ] 2>/dev/null && aendern -b "$1" -F normal || aendern -b "$1" -F short ;;
    fec|rate)   brauche "fec RATE" "$1"; aendern -r "$1" ;;
    video)      brauche "video DATEI [START]" "$1"; aendern -v "$1" -s "${2:-0}" ;;
    aendern)    brauche "aendern OPTIONEN" "$1"; aendern "$@" ;;
    neu)        exec "$HIER/bake_neu.sh" "$@" ;;
    aktuell)    [ -f "$CONF" ] && cat "$CONF" || echo "Noch nichts gemerkt." ;;
    loops)      ls -lh "$HIER"/loops/*.bin "$HIER"/*.bin 2>/dev/null | awk '{print $5, $6, $7, $8, $9}' ;;
    schreiben)  brauche "schreiben DATEI" "$1"; exec "$HIER/bake_schreiben.sh" "$1" ;;
    firmware)   brauche "firmware [-n] DATEI" "$1"; exec "$HIER/bake_firmware.sh" "$@" ;;
    sichern)    exec "$HIER/bake_firmware.sh" sichern ;;
    zurueck)    brauche "zurueck SICHERUNG" "$1"; exec "$HIER/bake_firmware.sh" zurueck "$1" ;;
    loeschen)   exec "$HIER/bake_aus.sh" --loeschen ;;
    info)       exec "$HIER/c3_befehl.sh" "${AN[@]}" INFO ;;
    heap)       exec "$HIER/c3_befehl.sh" "${AN[@]}" HEAP ;;
    pa)         exec "$HIER/c3_befehl.sh" "${AN[@]}" PA "$@" ;;
    bdc)        exec "$HIER/c3_befehl.sh" "${AN[@]}" BDC "$@" ;;
    befehl)     brauche "befehl TEXT" "$1"; exec "$HIER/c3_befehl.sh" "${AN[@]}" "$@" ;;
    qpskt|psk8t|a16t|a32t)
                OPT=()
                [ "$1" = -t ] && { OPT=(-t "$2"); shift 2; }
                brauche "$CMD [-t SEK] f_MHz baud sps ..." "$3"
                exec "$HIER/c3_befehl.sh" "${AN[@]}" "${OPT[@]}" "${CMD^^}" "$@" ;;
    ""|hilfe|help|-h|--help) hilfe ;;
    *)          echo "Unbekannter Befehl: $CMD" >&2; hilfe | sed -n '1,3p' >&2; echo "Alle Befehle: ./bake.sh hilfe" >&2; exit 1 ;;
esac

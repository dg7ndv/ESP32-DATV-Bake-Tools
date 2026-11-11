#!/bin/bash
# Alle Textbefehle der C3-Firmware (ok1cdj ESP32-DATV-SA, v0.2.0-sa) in einem Skript.
# Die Firmware kennt: INFO, HEAP, PA, BDC, VIDW, QPSKT, PSK8T, A16T, A32T. Gross-/Kleinschreibung ist hier egal.
#
# Aufruf:
#   ./cmd_esp32_DATV.sh [-a] [-t SEK] [-j] BEFEHL [Argumente]
#
#     -a        danach die Bake wieder einschalten (C3 neu starten)
#     -t SEK    so lange auf die Antwort warten (Standard 2 s, bei Sendebefehlen Sendedauer + 3 s)
#     -j        Rueckfrage bei "vidw erase" ueberspringen
#     -h        diese Hilfe
#
# Abfragen
#   info                      Firmware-Version, Baken-Parameter, gespeicherter Loop
#   heap                      freier Speicher
#   pa                        Zustand von PA-Enable (GPIO3)
#   pa 0 | pa 1               PA-Enable fuer die naechste Aussendung aus / ein (gilt nur einmal)
#
# Senden (Achtung: sendet wirklich)
#   qpskt | psk8t | a16t | a32t   f_MHz baud sps [amp [sekunden [if [target [dcI dcQ [g [phase [gamma [gamma2]]]]]]]]]
#     f_MHz      2300..2450 (Amateurfunkband ab 2320)
#     baud       Symbolrate, z. B. 333333
#     sps        Samples pro Symbol: 4, 8 oder 16, bei bestimmten Raten 16..232
#     amp        1..480, Standard 300 (= 0 dB), 13 = -27 dB
#     sekunden   1..86400, Standard 1800 (!): besser immer angeben
#     target     0 = Testfolge (PRBS) ohne PC-Daten; groesser 0 erwartet den Symbolstrom ueber USB (hier gesperrt)
#
# Loop im Flash (VIDW)
#   vidw erase                Loop loeschen: die Bake sendet danach nicht mehr (mit Rueckfrage)
#   vidw schreiben DATEI      Loop-Datei schreiben (BEGIN/DATA/END, laeuft ueber ./bake_schreiben.sh)
#
# Traeger-Kalibrierung (BDC); danach laeuft die Bake von selbst wieder an
#   bdc                       aktuelle Korrektur anzeigen
#   bdc get [f_MHz]           Korrektur fuer eine Frequenz
#   bdc I Q                   von Hand setzen (-512..512), die Bake startet damit sofort neu
#   bdc save                  aktuellen Wert fuer die Frequenz speichern
#   bdc put f_MHz I Q         Tabelleneintrag setzen, ohne zu senden
#   bdc list                  Tabelle ausgeben
#   bdc reset                 Tabelle loeschen
#   bdc test on [f_MHz]       nur den Traegerrest senden (zum Ausnullen);  bdc test off beendet
#
# Beispiele:
#   ./cmd_esp32_DATV.sh -a heap                           Speicher abfragen, Bake danach wieder an
#   ./cmd_esp32_DATV.sh info
#   ./cmd_esp32_DATV.sh pa 1
#   ./cmd_esp32_DATV.sh qpskt 2345 333333 16 100 8 0 0    8 s QPSK-Testfolge auf 2345 MHz, amp 100
#   ./cmd_esp32_DATV.sh -a psk8t 2344.826 125000 16 13 5  5 s 8PSK, leise, danach Bake an
#   ./cmd_esp32_DATV.sh bdc list
#   ./cmd_esp32_DATV.sh bdc put 2345 3 -5
#   ./cmd_esp32_DATV.sh vidw schreiben loops/loop_N0CALL_2344.826_333333_amp480.bin
#
# Jeder Befehl haelt die Bake an; ausser nach BDC bleibt sie bis zum Neustart aus (-a oder ./bake_an.sh).
# Frequenz und Pegel der Bake stehen im Loop: dafuer ./bake.sh freq ... / pegel ...
# Selbst ausprobiert: INFO, HEAP, QPSKT, VIDW. Die uebrigen stammen aus dem Quelltext (Branch xiao-panel).
AN=0 WARTEN="" JA=0
hilfe() { sed -n '2,/^AN=/p' "$0" | sed '$d; s/^# \{0,1\}//'; }
fehler() { echo "$*   (Hilfe: $0 -h)" >&2; exit 1; }
zahl() { [[ $1 =~ ^-?[0-9]+([.][0-9]+)?$ ]]; }

while getopts "at:jh" o; do
    case $o in
        a) AN=1 ;; t) WARTEN=$OPTARG ;; j) JA=1 ;;
        *) hilfe; exit 0 ;;
    esac
done
shift $((OPTIND - 1))
[ $# -gt 0 ] || { hilfe; exit 0; }
source "$(dirname "$0")/bake_common.sh"

CMD=${1^^}; shift
case $CMD in
    HILFE|HELP) hilfe; exit 0 ;;
    INFO|HEAP)
        [ $# -eq 0 ] || fehler "$CMD hat keine Argumente." ;;
    PA)
        [ $# -eq 0 ] || [ "$*" = 0 ] || [ "$*" = 1 ] || fehler "Aufruf: pa | pa 0 | pa 1" ;;
    QPSKT|PSK8T|A16T|A32T)
        [ $# -ge 3 ] || fehler "Aufruf: ${CMD,,} f_MHz baud sps [amp [sekunden [if [target ...]]]]"
        for w in "$@"; do zahl "$w" || fehler "Keine Zahl: $w"; done
        awk -v f="$1" 'BEGIN { exit !(f >= 2300 && f <= 2450) }' || fehler "Frequenz $1 MHz liegt ausserhalb 2300..2450."
        [ -z "$4" ] || { [ "$4" -ge 1 ] && [ "$4" -le 480 ]; } 2>/dev/null || fehler "amp $4 liegt ausserhalb 1..480."
        [ -z "$5" ] || { [ "$5" -ge 1 ] && [ "$5" -le 86400 ]; } 2>/dev/null || fehler "sekunden $5 liegt ausserhalb 1..86400."
        [ "${7:-0}" = 0 ] || fehler "target $7: der C3 erwartet dann den Symbolstrom ueber USB, das kann dieses Skript nicht (tx_dvbs.py)."
        [ -n "$5" ] || echo "Achtung: ohne Angabe sendet der C3 1800 s. Abbrechen: $0 info" >&2
        [ -n "$WARTEN" ] || WARTEN=$(( ${5:-2} > 60 ? 5 : ${5:-2} + 3 )) ;;
    VIDW)
        case ${1^^} in
            ERASE)
                [ $# -eq 1 ] || fehler "Aufruf: vidw erase"
                if [ "$JA" != 1 ]; then
                    read -r -p "Loop im C3 wirklich loeschen? Die Bake sendet danach nicht mehr. [j/N] " A
                    [ "$A" = j ] || [ "$A" = J ] || { echo "Nichts geloescht."; exit 0; }
                fi
                set -- ERASE; [ -n "$WARTEN" ] || WARTEN=20 ;;
            SCHREIBEN|WRITE)
                [ -f "$2" ] || fehler "Aufruf: vidw schreiben DATEI"
                exec "$HIER/bake_schreiben.sh" "$2" ;;
            *)  fehler "Aufruf: vidw erase | vidw schreiben DATEI  (BEGIN/DATA/END brauchen Binaerdaten, das macht 'schreiben')" ;;
        esac ;;
    BDC)
        case ${1^^} in
            ""|LIST|RESET|SAVE) [ $# -le 1 ] || fehler "bdc ${1,,} hat keine weiteren Argumente." ;;
            GET)   [ $# -le 2 ] || fehler "Aufruf: bdc get [f_MHz]" ;;
            PUT)   [ $# -eq 4 ] || fehler "Aufruf: bdc put f_MHz I Q" ;;
            TEST)  [ "${2,,}" = on ] || [ "${2,,}" = off ] || fehler "Aufruf: bdc test on [f_MHz] | bdc test off" ;;
            *)     [ $# -eq 2 ] && zahl "$1" && zahl "$2" || fehler "Aufruf: bdc | bdc get [f] | bdc I Q | bdc save | bdc put f I Q | bdc list | bdc reset | bdc test on|off" ;;
        esac
        [ $# -eq 0 ] || set -- "${1^^}" "${@:2}" ;;
    *)  fehler "Unbekannter Befehl: $CMD. Die Firmware kennt INFO, HEAP, PA, BDC, VIDW, QPSKT, PSK8T, A16T, A32T." ;;
esac

pruefe_port
if BELEGT=$(fuser "$C3_PORT" 2>/dev/null) && [ -n "$BELEGT" ]; then
    echo "Port belegt (PID$BELEGT): ein anderes Programm benutzt den C3 gerade." >&2
    exit 1
fi

ZEILE="$CMD${*:+ $*}"
echo "> $ZEILE"
python3 - "$C3_PORT" "${WARTEN:-2}" "$ZEILE" <<'EOF'
import sys
import time

import serial

s = serial.Serial(sys.argv[1], 115200, timeout=0.2)
time.sleep(0.5)
s.reset_input_buffer()
s.write(b"\n" + sys.argv[3].encode() + b"\n")
end, buf = time.time() + float(sys.argv[2]), b""
while time.time() < end:
    buf += s.read(4096)
text = buf.decode(errors="replace").strip()
print(text or "keine Antwort vom C3 (Download-Modus? ./c3_reset.sh)")
if any(l.startswith("ERR " + sys.argv[3].split()[0]) or l.startswith("ERR ?") for l in text.splitlines()):
    sys.exit(2)                                               # der C3 hat den Befehl abgelehnt
sys.exit(0 if text else 1)
EOF
STATUS=$?
if [ "$AN" = 1 ]; then
    "$HIER/bake_an.sh"
elif [ "$CMD" = BDC ]; then
    echo "(nach BDC laeuft die Bake von selbst wieder an; Zustand: ./bake_status.sh)"
else
    echo "(Bake ist jetzt aus: ./bake_an.sh schaltet sie wieder ein)"
fi
exit $STATUS

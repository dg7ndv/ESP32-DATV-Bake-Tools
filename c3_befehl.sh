#!/bin/bash
# Schickt einen Textbefehl an den C3 und zeigt die Antwort.
# Befehle: INFO, HEAP, PA, PA 0|1, BDC ..., VIDW ERASE, QPSKT / PSK8T / A16T / A32T ... (Liste in BAKE.md)
# Achtung: jeder gueltige Befehl schaltet die Bake aus, bis der C3 neu startet. Mit -a laeuft sie danach wieder an.
# Ausnahme BDC: danach startet die Bake von selbst wieder.
#
#   ./c3_befehl.sh HEAP                              Antwort zeigen, Bake bleibt aus
#   ./c3_befehl.sh -a INFO                           danach Bake wieder an
#   ./c3_befehl.sh -t 10 QPSKT 2345 333333 16 100 8 0 0     8 s Testaussendung, 10 s auf Antwort warten
#   ./c3_befehl.sh BDC LIST
AN=0 WARTEN=2
while getopts "at:h" o; do
    case $o in
        a) AN=1 ;; t) WARTEN=$OPTARG ;;
        *) sed -n '2,/^AN=/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    esac
done
shift $((OPTIND - 1))
[ $# -gt 0 ] || { echo "Aufruf: $0 [-a] [-t Sekunden] BEFEHL ...   (-h: Hilfe)" >&2; exit 1; }
source "$(dirname "$0")/bake_common.sh"
pruefe_port
if BELEGT=$(fuser "$C3_PORT" 2>/dev/null) && [ -n "$BELEGT" ]; then
    echo "Port belegt (PID$BELEGT): ein anderes Programm benutzt den C3 gerade." >&2
    exit 1
fi

python3 - "$C3_PORT" "$WARTEN" "$*" <<'EOF'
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
sys.exit(0 if text else 1)
EOF
STATUS=$?
if [ "$AN" = 1 ]; then
    "$HIER/bake_an.sh"
elif [ "$1" = BDC ]; then
    echo "(nach BDC laeuft die Bake von selbst wieder an; Zustand: ./bake_status.sh)"
else
    echo "(Bake ist jetzt aus: ./bake_an.sh schaltet sie wieder ein)"
fi
exit $STATUS

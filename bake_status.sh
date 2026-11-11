#!/bin/bash
# Fragt den Zustand der Bake ab, ohne den C3 neu zu starten.
# Der C3 bekommt eine Leerzeile: eine laufende Bake pausiert dadurch 5 s, startet neu und meldet ihre Frequenz.
# Kommt nichts, wird INFO gefragt (die Bake ist dann ohnehin aus und bleibt es bis ./bake_an.sh).
#
#   ./bake_status.sh
source "$(dirname "$0")/bake_common.sh"
pruefe_port
if BELEGT=$(fuser "$C3_PORT" 2>/dev/null) && [ -n "$BELEGT" ]; then
    echo "Port belegt (PID$BELEGT): ein anderes Programm benutzt den C3 gerade (Sender-GUI, tx_dvbs.py, Schreibvorgang)."
    ps -o args= -p $BELEGT | cut -c1-150
    exit 1
fi

python3 - "$C3_PORT" <<'EOF'
import re
import sys
import time

import serial

s = serial.Serial(sys.argv[1], 115200, timeout=0.2)


def listen(t, stop=None):
    end, buf = time.time() + t, b""
    while time.time() < end and not (stop and re.search(stop, buf)):
        buf += s.read(4096)
    return buf.decode(errors="replace")


time.sleep(0.5)
s.reset_input_buffer()
s.write(b"\n")
text = listen(9, rb"LO \d+ Hz[^\r\n]*[\r\n]|ERR beacon[^\r\n]*[\r\n]")
lo = re.findall(r"LO (\d+) Hz", text)
if lo:
    print(f"Bake AN: {int(lo[-1]) / 1e6:.3f} MHz (hat fuer die Abfrage 5 s pausiert)")
    sys.exit(0)
if "ERR beacon" in text:
    print("Bake AUS: " + re.search(r"ERR beacon[^\r\n]*", text).group(0) + "  (kein Loop im C3: ./bake_schreiben.sh LOOP.bin)")
    sys.exit(1)
s.write(b"INFO\n")
info = [l for l in listen(2).splitlines() if l.startswith(("FW", "VIDW"))]
if info:
    print("Bake AUS bis zum naechsten Reset (einschalten: ./bake_an.sh)")
    print("\n".join(info))
else:
    print("Keine Antwort vom C3: vermutlich im Download-Modus (./c3_reset.sh)")
sys.exit(1)
EOF

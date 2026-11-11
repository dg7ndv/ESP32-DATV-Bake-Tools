#!/bin/bash
# Schaltet die Bake aus.
#
#   ./bake_aus.sh            aus bis zum naechsten Reset / Einschalten (der Loop bleibt im C3)
#   ./bake_aus.sh --loeschen Loop aus dem C3 loeschen: sendet auch nach dem Einschalten nichts mehr
#   ./c3_reset.sh            wieder einschalten (solange ein Loop im C3 liegt)
set -e
source "$(dirname "$0")/bake_common.sh"
pruefe_port

if [ "$1" = "--loeschen" ]; then
    pruefe_werkzeuge
    exec python3 "$ATV_DIR/tx/c3_vidw.py" --erase --port "$C3_PORT"
fi

python3 - "$C3_PORT" <<'EOF'
import sys
import time

import serial

s = serial.Serial(sys.argv[1], 115200, timeout=0.2)
time.sleep(1.2)
s.reset_input_buffer()
s.write(b"\nINFO\n")                                         # ein gueltiges Kommando haelt die Bake bis zum Reset an
end, buf = time.time() + 2, b""
while time.time() < end:
    buf += s.read(4096)
text = buf.decode(errors="replace")
print(text.strip() or "keine Antwort vom C3 (Download-Modus? ./c3_reset.sh)")
sys.exit(0 if "ESP32DATV" in text else 1)
EOF

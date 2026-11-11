#!/bin/bash
# Startet den C3 sauber neu (auch aus dem ROM-Download-Modus "waiting for download") und prueft, ob die Bake anlaeuft.
#
# Der Neustart geht ueber esptool mit Watchdog-Reset. Ein blosser RTS-Impuls startet den C3 zwar auch neu, danach landete
# er aber beim naechsten Oeffnen des Ports im Download-Modus (zweimal beobachtet, Ursache nicht geklaert).
# Zur Pruefung bekommt der C3 eine Leerzeile: das haelt die Bake 5 s an, danach startet sie neu und meldet ihre Frequenz.
#
#   ./c3_reset.sh
set -e
source "$(dirname "$0")/bake_common.sh"
pruefe_port

esptool --chip esp32c3 --port "$C3_PORT" --before default-reset --after watchdog-reset --no-stub read-mem 0x60004038 >/dev/null

python3 - "$C3_PORT" <<'EOF'
import os
import re
import sys
import time

import serial

port = sys.argv[1]
time.sleep(1.0)
end = time.time() + 10                                       # der C3 meldet sich nach dem Reset neu am USB an
while not os.path.exists(port) and time.time() < end:
    time.sleep(0.2)
time.sleep(1.0)
s = serial.Serial(port, 115200, timeout=0.2)
s.write(b"\n")
end, buf = time.time() + 9, b""
while time.time() < end and not re.search(rb"LO \d+ Hz[^\r\n]*[\r\n]|ERR[^\r\n]*[\r\n]|waiting for download", buf):
    buf += s.read(4096)
text = buf.decode(errors="replace").strip()
print(text or "keine Meldung vom C3")
lo = re.findall(r"LO (\d+) Hz", text)
if lo:
    print(f"Bake laeuft auf {int(lo[-1]) / 1e6:.3f} MHz.")
sys.exit(0 if lo else 1)
EOF

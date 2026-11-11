#!/bin/bash
# Schreibt einen fertigen Loop ueber USB in den C3 und startet ihn neu, damit die Bake sofort laeuft.
# Achtung: danach sendet der C3 (Antenne oder Abschluss anschliessen).
#
#   ./bake_schreiben.sh loops/loop_N0CALL_2345_333333_amp13.bin
#   ./bake_schreiben.sh loop_N0CALL_amp300.bin
#   C3_PORT=/dev/ttyACM0 ./bake_schreiben.sh loop.bin
set -e
source "$(dirname "$0")/bake_common.sh"
[ -f "$1" ] || { echo "Aufruf: $0 LOOP.bin" >&2; exit 1; }
pruefe_werkzeuge
pruefe_port

if BELEGT=$(fuser "$C3_PORT" 2>/dev/null) && [ -n "$BELEGT" ]; then
    echo "Port belegt (PID$BELEGT): erst die Sender-GUI / tx_dvbs.py stoppen." >&2
    exit 1
fi
# Erst sauber neu starten: nach einem Live-Stream oder im Download-Modus antwortet der C3 sonst nicht auf das Schreibkommando.
"$HIER/c3_reset.sh" >/dev/null || true
if ! python3 "$ATV_DIR/tx/c3_vidw.py" "$1" --port "$C3_PORT"; then
    echo "Schreiben fehlgeschlagen: ./c3_reset.sh ausfuehren und noch einmal versuchen." >&2
    exit 1
fi
"$HIER/c3_reset.sh"

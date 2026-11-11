#!/bin/bash
# Schaltet die Bake ein: startet den C3 neu, danach sendet er den gespeicherten Loop von selbst.
# Achtung: der C3 sendet (Antenne oder Abschluss anschliessen).
#
#   ./bake_an.sh
#   ./bake_aus.sh            wieder aus
source "$(dirname "$0")/bake_common.sh"

MELDUNG=$("$HIER/c3_reset.sh")
STATUS=$?
echo "$MELDUNG"
if echo "$MELDUNG" | grep -q "ERR beacon"; then
    echo "Kein Loop im C3: mit ./bake_schreiben.sh LOOP.bin oder ./bake_neu.sh einspielen." >&2
fi
exit $STATUS

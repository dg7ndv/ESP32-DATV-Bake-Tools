#!/bin/bash
# Zeigt Firmware-Version, Baken-Parameter und den gespeicherten Loop des C3.
# Kurzform von ./c3_befehl.sh INFO; die Bake ist danach aus, mit -a laeuft sie wieder an.
#
#   ./info.sh
#   ./info.sh -a             danach Bake wieder an
#   ./info.sh -h             diese Hilfe
OPT=()
case $1 in -h|--help|hilfe) sed -n '2,/^OPT=/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;; esac
while [ "$1" = -a ] || [ "$1" = -t ]; do
    if [ "$1" = -t ]; then OPT+=(-t "$2"); shift 2; else OPT+=(-a); shift; fi
done
exec "$(dirname "$0")/c3_befehl.sh" "${OPT[@]}" INFO "$@"

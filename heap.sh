#!/bin/bash
# Zeigt den freien Speicher des C3.
# Kurzform von ./c3_befehl.sh HEAP; die Bake ist danach aus, mit -a laeuft sie wieder an.
#
#   ./heap.sh
#   ./heap.sh -a             danach Bake wieder an
#   ./heap.sh -h             diese Hilfe
OPT=()
case $1 in -h|--help|hilfe) sed -n '2,/^OPT=/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;; esac
while [ "$1" = -a ] || [ "$1" = -t ]; do
    if [ "$1" = -t ]; then OPT+=(-t "$2"); shift 2; else OPT+=(-a); shift; fi
done
exec "$(dirname "$0")/c3_befehl.sh" "${OPT[@]}" HEAP "$@"

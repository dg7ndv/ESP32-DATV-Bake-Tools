#!/bin/bash
# PA-Enable (GPIO3) abfragen oder fuer die naechste Aussendung setzen (gilt nur einmal).
# Kurzform von ./c3_befehl.sh PA; die Bake ist danach aus, mit -a laeuft sie wieder an.
#
#   ./pa.sh                  Zustand abfragen
#   ./pa.sh 1                bei der naechsten Aussendung einschalten
#   ./pa.sh 0                ausschalten
#   ./pa.sh -h               diese Hilfe
OPT=()
case $1 in -h|--help|hilfe) sed -n '2,/^OPT=/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;; esac
while [ "$1" = -a ] || [ "$1" = -t ]; do
    if [ "$1" = -t ]; then OPT+=(-t "$2"); shift 2; else OPT+=(-a); shift; fi
done
exec "$(dirname "$0")/c3_befehl.sh" "${OPT[@]}" PA "$@"

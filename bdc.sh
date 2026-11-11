#!/bin/bash
# Traeger-Kalibrierung (DC-Korrektur) des C3 abfragen oder setzen.
# Kurzform von ./c3_befehl.sh BDC; die Bake startet danach von selbst wieder.
#
#   ./bdc.sh                 aktuelle Korrektur
#   ./bdc.sh LIST            gespeicherte Tabelle
#   ./bdc.sh GET 2345        Wert fuer eine Frequenz
#   ./bdc.sh 3 -5            von Hand setzen (i q, -512..512): die Bake startet damit sofort neu
#   ./bdc.sh SAVE            aktuellen Wert fuer die Frequenz speichern
#   ./bdc.sh PUT 2345 3 -5   Tabelleneintrag setzen, ohne zu senden
#   ./bdc.sh TEST on 2345    nur den Traegerrest senden (zum Ausnullen);  ./bdc.sh TEST off
#   ./bdc.sh RESET           Tabelle loeschen
#   ./bdc.sh -h              diese Hilfe
OPT=()
case $1 in -h|--help|hilfe) sed -n '2,/^OPT=/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;; esac
while [ "$1" = -a ] || [ "$1" = -t ]; do
    if [ "$1" = -t ]; then OPT+=(-t "$2"); shift 2; else OPT+=(-a); shift; fi
done
exec "$(dirname "$0")/c3_befehl.sh" "${OPT[@]}" BDC "$@"

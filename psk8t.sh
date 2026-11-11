#!/bin/bash
# Testaussendung 8PSK ueber den C3, ohne Loop. Achtung: sendet wirklich.
# Kurzform von ./c3_befehl.sh PSK8T; die Bake ist danach aus, mit -a laeuft sie wieder an.
#
# Aufruf:
#   ./psk8t.sh [-a] [-t SEK] f_MHz baud sps [amp [sekunden [if [target]]]]
#
#     -a          danach die Bake wieder einschalten
#     -t SEK      so lange auf die Antwort des C3 warten (Standard 2; Sendedauer + 3 nehmen)
#     -h          diese Hilfe
#     f_MHz       Frequenz 2300..2450, Amateurfunkband ab 2320
#     baud        Symbolrate, z. B. 333333
#     sps         Abtastwerte je Symbol, z. B. 16
#     amp         Pegel 1..480: 300 = 0 dB, 13 = -27 dB
#     sekunden    Sendedauer
#     if target   beide 0 lassen: target 0 = der C3 erzeugt die Testfolge (PRBS) selbst, kein Bild
#
# Beispiele:
#   ./psk8t.sh -t 11 2345 333333 16 100 8 0 0       8 s auf 2345 MHz, 333 kS/s, amp 100
#   ./psk8t.sh -a -t 8 2344.826 125000 16 13 5 0 0  5 s leise mit 125 kS/s, danach Bake wieder an
#   ./psk8t.sh -h
#
# Die Beispiele sind Muster: welche baud/sps-Paare bei 8PSK gehen, meldet der C3 mit ERR.
OPT=()
hilfe() { sed -n '2,/^OPT=/p' "$0" | sed '$d; s/^# \{0,1\}//'; }
while [ "$1" = -a ] || [ "$1" = -t ]; do
    if [ "$1" = -t ]; then OPT+=(-t "$2"); shift 2; else OPT+=(-a); shift; fi
done
case $1 in -h|--help|hilfe) hilfe; exit 0 ;; esac
[ $# -ge 3 ] || { hilfe >&2; exit 1; }                         # ohne Frequenz, baud und sps nichts senden
exec "$(dirname "$0")/c3_befehl.sh" "${OPT[@]}" PSK8T "$@"

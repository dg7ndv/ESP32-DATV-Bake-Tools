#!/bin/bash
# Baut einen neuen Baken-Loop fuer den ESP32-C3 (ok1cdj-Firmware) und schreibt ihn in den C3.
# Frequenz, Pegel, Symbolrate und Rufzeichen stehen im Loop: fuer andere Werte neu bauen.
#
#   ./bake_neu.sh [Optionen]
#     -f MHz      Frequenz 2300..2450, Dezimalpunkt (Standard 2345)
#     -a AMP      Pegel 1..480: 300 = 0 dB (ein paar mW), 13 = -27 dB (Standard 13)
#     -b BAUD     Symbolrate: 40000 50000 100000 125000 250000 333333 (Standard 333333)
#     -r RATE     QPSK-Coderate, z. B. 1/2 2/3 3/4 5/6 (Standard 3/4)
#     -F FRAME    normal | short (Standard: normal ab 250000 Bd, sonst short)
#     -v DATEI    Videodatei (Standard media/sintel_trailer.mp4)
#     -s SEK      Startzeit im Video (Standard 10)
#     -t SEK      Laenge des Loops (Standard 20)
#     -c CALL     Rufzeichen (Standard N0CALL)
#     -o DATEI    Ausgabedatei (Standard loops/loop_<CALL>_<MHz>_<Bd>_amp<AMP>.bin)
#     -n          nur bauen, nicht in den C3 schreiben
#
# Beispiele:
#   ./bake_neu.sh                               2345 MHz, 333 kS/s, -27 dB (Test am Tisch)
#   ./bake_neu.sh -a 300                        dasselbe mit vollem Pegel
#   ./bake_neu.sh -f 2403.75 -a 300             andere Frequenz
#   ./bake_neu.sh -b 125000 -r 2/3 -t 30        schmaler und robuster, 30 s
#   ./bake_neu.sh -b 40000 -F short             ganz schmal (kleines Bild, 5 Bilder/s)
#   ./bake_neu.sh -v ~/Videos/meins.mp4 -s 0    eigenes Video von Anfang an
#   ./bake_neu.sh -n -o /tmp/test.bin           nur die Datei erzeugen
set -e
source "$(dirname "$0")/bake_common.sh"

FREQ=2345 AMP=13 BAUD=333333 RATE=3/4 FRAME="" VIDEO="$HIER/media/sintel_trailer.mp4" START=10 SEK=20 CALL=N0CALL OUT="" NUR_BAUEN=0
[ -f "$HIER/station.conf" ] && CALL=$(source "$HIER/station.conf"; echo "${CALL:-N0CALL}")   # Rufzeichen der Station
while getopts "f:a:b:r:F:v:s:t:c:o:nh" o; do
    case $o in
        f) FREQ=$OPTARG ;; a) AMP=$OPTARG ;; b) BAUD=$OPTARG ;; r) RATE=$OPTARG ;; F) FRAME=$OPTARG ;;
        v) VIDEO=$OPTARG ;; s) START=$OPTARG ;; t) SEK=$OPTARG ;; c) CALL=$OPTARG ;; o) OUT=$OPTARG ;; n) NUR_BAUEN=1 ;;
        *) sed -n '2,/^set -e/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    esac
done
[ -n "$FRAME" ] || { [ "$BAUD" -ge 250000 ] && FRAME=normal || FRAME=short; }
[ -n "$OUT" ] || { mkdir -p "$HIER/loops"; OUT="$HIER/loops/loop_${CALL}_${FREQ}_${BAUD}_amp${AMP}.bin"; }

pruefe_werkzeuge
[ -f "$VIDEO" ] && VIDEO=$(realpath "$VIDEO")                # absolut: aktuell.conf gilt aus jedem Verzeichnis
OUT=$(realpath -m "$OUT")
[ -f "$VIDEO" ] || { echo "Video nicht gefunden: $VIDEO" >&2; exit 1; }
if [ ! -x "$ATV_DIR/build/s2enc/s2enc" ]; then              # der DVB-S2-Encoder, einmalig
    mkdir -p "$ATV_DIR/build/s2enc"
    gcc -O2 -std=c11 "$ATV_DIR/android/native/dvbs2enc/dvbs2enc.c" "$ATV_DIR/android/native/dvbs2enc/s2enc_cli.c" -o "$ATV_DIR/build/s2enc/s2enc"
fi

python3 "$ATV_DIR/tx/make_flash_loop.py" "$VIDEO" --baud "$BAUD" --rate "$RATE" --frame "$FRAME" --start "$START" --seconds "$SEK" \
    --call "$CALL" --freq "$FREQ" --amp "$AMP" -o "$OUT"
echo "Loop: $OUT   (Transportstrom zum Ansehen: ffplay $OUT.ts)"

[ "$NUR_BAUEN" = 1 ] && exit 0
"$HIER/bake_schreiben.sh" "$OUT"
# Parameter des Loops im C3 merken: "./bake.sh freq ..." / "pegel ..." bauen damit neu.
mkdir -p "$HIER/loops"
{
    printf 'FREQ=%q\nAMP=%q\nBAUD=%q\nRATE=%q\nFRAME=%q\n' "$FREQ" "$AMP" "$BAUD" "$RATE" "$FRAME"
    printf 'VIDEO=%q\nSTART=%q\nSEK=%q\nCALL=%q\nLOOP=%q\n' "$VIDEO" "$START" "$SEK" "$CALL" "$OUT"
} > "$HIER/loops/aktuell.conf"

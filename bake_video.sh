#!/bin/bash
# Macht ein eigenes Video fuer den Baken-Loop: ein Testbild mit Rufzeichen, ein eigenes Bild als Standbild
# oder eine Bildfolge aus allen Bildern und Videos eines Verzeichnisses.
# Das Video wird danach mit ./bake_neu.sh -v ... -s 0 zum Loop und in den C3 geschrieben.
#
#   ./bake_video.sh [Optionen]
#     -C DATEI    andere Stationsdatei statt station.conf (als erste Option angeben)
#     -c CALL     Rufzeichen im Testbild
#     -l LOC      Locator im Testbild
#     -x TEXT     freie Textzeile, z. B. "13 cm DATV Bake"
#     -i TEXT     zweite Textzeile, z. B. "2344.826 MHz  333 kS/s"
#                 Rufzeichen, Locator, Stadt, Name, TX, Equipment, Spiegelgroesse und die Textzeilen stehen in
#                 station.conf (dort aendern); -c -l -x -i gelten nur fuer diesen einen Aufruf
#     -b BILD     eigenes Bild (png/jpg/webp) statt des Testbilds; wird auf 854x480 eingepasst
#     -V VERZ     Bildfolge aus einem Verzeichnis: alle Bilder (png jpg jpeg webp bmp gif) und Videos (mp4 mkv mov ts),
#                 nach Namen sortiert, ohne Unterverzeichnisse; Videos laufen ganz, ohne Ton
#     -d SEK      Standzeit je Bild in der Bildfolge (Standard 20)
#     -k          Bildfolge mit dem Rufzeichen-Testbild beginnen
#     -u TEXT     Text unten in jedes Bild und Video einblenden, z. B. "N0CALL JO00AA" (Balken am unteren Rand;
#                 nicht im Rufzeichen-Testbild). Dauerhaft: UNTEN="..." in station.conf; -u "" schaltet es ab
#     -t SEK      Laenge bei Testbild / einzelnem Bild (Standard 25: reicht fuer einen 20-s-Loop)
#     -o DATEI    Ausgabe (Standard media/bake_<CALL>.mp4, bei -V media/folge_<Verzeichnisname>.mp4)
#     -w          danach gleich den Loop bauen und in den C3 schreiben (Frequenz und Pegel wie zuletzt,
#                 Symbolrate so hoch, wie das Video in den Flash passt); die Bake laeuft dann damit
#     -h          diese Hilfe
#
# Beispiele:
#   ./bake_video.sh                                          Testbild mit N0CALL und JO00AA
#   ./bake_video.sh -x "13 cm DATV Bake" -i "2344.826 MHz  333 kS/s"
#   ./bake_video.sh -b ~/Bilder/meinbild.png -o media/meinbild.mp4
#   ./bake_video.sh -V ~/Bilder/bake -k           Bildfolge, Testbild vorweg, 20 s je Bild
#   ./bake_video.sh -V ~/Bilder/bake -k -d 2      dasselbe mit 2 s je Bild
#   ./bake_video.sh -V ~/Bilder/bake -k -w        Bildfolge bauen und gleich in den C3 schreiben
#   ./bake_video.sh -V ~/Bilder/bake -u "N0CALL JO00AA"   Rufzeichen unten in jedem Bild
#   ./bake_neu.sh -v media/bake_N0CALL.mp4 -s 0 -f 2344.826 -a 480      daraus den Loop bauen und schreiben
#   ./bake.sh video media/bake_N0CALL.mp4                    dasselbe mit den gemerkten Werten
#
# Laenge: der Loop darf hoechstens so lang sein wie das Video (./bake_neu.sh -t SEK; das Skript nennt den Wert).
# In den Flash passen bei 333 kS/s rund 36 s, bei 250 kS/s 49 s, bei 125 kS/s 98 s, bei 100 kS/s 123 s,
# bei 50 kS/s 246 s. Das Skript nennt am Ende die hoechste Symbolrate, mit der das ganze Video passt.
# Fuer ein einzelnes bewegtes Video braucht es dieses Skript nicht: ./bake_neu.sh -v film.mp4 -s STARTSEKUNDE
# Der Loop hat bei 333 kS/s 480 px Breite und 15 Bilder/s, darunter 320 px und 5 Bilder/s: grosse Schrift nehmen.
set -e
HIER=$(cd "$(dirname "$0")" && pwd)
CALL=N0CALL LOC="" STADT="" NAME="" TX="" EQUIPMENT="" SPIEGEL="" TEXT="ESP32-C3 DATV" INFO="" UNTEN=""
[ -f "$HIER/station.conf" ] && source "$HIER/station.conf"    # Stationsdaten; die Optionen unten gehen vor
BILD="" VERZ="" STAND=20 KENNUNG=0 SCHREIBEN=0 SEK=25 OUT=""
while getopts "C:c:l:x:i:b:V:d:ku:t:o:wh" o; do
    case $o in
        C) [ -f "$OPTARG" ] || { echo "Konfigurationsdatei nicht gefunden: $OPTARG" >&2; exit 1; }; source "$OPTARG" ;;
        c) CALL=$OPTARG ;; l) LOC=$OPTARG ;; x) TEXT=$OPTARG ;; i) INFO=$OPTARG ;; b) BILD=$OPTARG ;; V) VERZ=${OPTARG%/} ;;
        d) STAND=$OPTARG ;; k) KENNUNG=1 ;; u) UNTEN=$OPTARG ;; w) SCHREIBEN=1 ;; t) SEK=$OPTARG ;; o) OUT=$OPTARG ;;
        *) sed -n '2,/^set -e/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    esac
done
mkdir -p "$HIER/media"
FF=(ffmpeg -nostdin -hide_banner -loglevel error -y)
X264=(-c:v libx264 -preset slow -crf 18 -pix_fmt yuv420p -an)
EINPASSEN="scale=854:480:force_original_aspect_ratio=decrease,pad=854:480:(ow-iw)/2:(oh-ih)/2,setsar=1,fps=15,format=yuv420p"

testbild() {                                                  # $1: Ausgabe-PNG
    local TECHNIK=() Z
    for Z in "$TX" "$EQUIPMENT" "${SPIEGEL:+Spiegel $SPIEGEL}"; do [ -n "$Z" ] && TECHNIK+=("$Z"); done
    Z=$(printf '%s, ' "${TECHNIK[@]}")
    python3 - "$1" "$CALL" "$(echo $NAME $LOC)" "$STADT" "${Z%, }" "$TEXT" "$INFO" <<'EOF'
import sys

from PIL import Image, ImageDraw, ImageFont

out, call = sys.argv[1:3]
unten = [s for s in sys.argv[3:] if s]                       # Name + Locator, Stadt, Technik, Text, Info
W, H, BALKEN = 854, 480, 200
FETT = "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"
img = Image.new("RGB", (W, H), (0, 0, 40))
d = ImageDraw.Draw(img)
farben = [(191, 191, 191), (191, 191, 0), (0, 191, 191), (0, 191, 0), (191, 0, 191), (191, 0, 0), (0, 0, 191)]
for n, f in enumerate(farben):                                # 75-%-Farbbalken oben
    d.rectangle([n * W // 7, 0, (n + 1) * W // 7, BALKEN], fill=f)
for n in range(8):                                            # Grautreppe darunter
    g = n * 255 // 7
    d.rectangle([n * W // 8, BALKEN, (n + 1) * W // 8, BALKEN + 30], fill=(g, g, g))


def zeile(s, y, hoehe, farbe):
    font = ImageFont.truetype(FETT, hoehe)
    while d.textlength(s, font=font) > W - 30 and hoehe > 12:    # zu lange Zeilen kleiner setzen
        hoehe -= 2
        font = ImageFont.truetype(FETT, hoehe)
    d.text((W / 2, y), s, font=font, fill=farbe, anchor="mm")


gross = 110 if len(unten) <= 3 else 84                        # mit vielen Zeilen das Rufzeichen kleiner
zeile(call, 240 + gross * 0.55, gross, (255, 255, 255))
oben = 250 + gross
schritt = min(40, (H - 8 - oben) / max(len(unten), 1))
for n, s in enumerate(unten):
    zeile(s, oben + schritt * (n + 0.5), int(schritt * 0.82), (255, 230, 0) if n == 0 else (220, 220, 220))
img.save(out)
EOF
}

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
FILTER=(-vf "$EINPASSEN")                                     # ohne Einblendung
if [ -n "$UNTEN" ]; then                                      # Balken mit Text als durchsichtiges Bild, wird ueberlagert
    python3 - "$TMP/unten.png" "$UNTEN" <<'EOF'
import sys

from PIL import Image, ImageDraw, ImageFont

W, H, HOEHE, GROESSE = 854, 480, 56, 38
FETT = "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"
img = Image.new("RGBA", (W, H), (0, 0, 0, 0))
d = ImageDraw.Draw(img)
d.rectangle([0, H - HOEHE, W, H], fill=(0, 0, 0, 170))
font = ImageFont.truetype(FETT, GROESSE)
while d.textlength(sys.argv[2], font=font) > W - 30 and GROESSE > 12:    # zu langen Text kleiner setzen
    GROESSE -= 2
    font = ImageFont.truetype(FETT, GROESSE)
d.text((W / 2, H - HOEHE / 2), sys.argv[2], font=font, fill=(255, 255, 255, 255), anchor="mm")
img.save(sys.argv[1])
EOF
    FILTER=(-i "$TMP/unten.png" -filter_complex "[0:v]$EINPASSEN[v];[v][1:v]overlay=0:0,format=yuv420p")
    echo "Einblendung unten: $UNTEN"
fi

if [ -n "$VERZ" ]; then                                       # Bildfolge aus einem Verzeichnis
    [ -d "$VERZ" ] || { echo "Verzeichnis nicht gefunden: $VERZ" >&2; exit 1; }
    [ -n "$OUT" ] || OUT="$HIER/media/folge_$(basename "$VERZ").mp4"
    N=0; : > "$TMP/liste.txt"
    teil() { N=$((N + 1)); T=$(printf '%s/teil%03d.mp4' "$TMP" "$N"); echo "file '$T'" >> "$TMP/liste.txt"; }
    if [ "$KENNUNG" = 1 ]; then
        testbild "$TMP/kennung.png"; teil
        "${FF[@]}" -loop 1 -framerate 15 -i "$TMP/kennung.png" -t "$STAND" -vf "$EINPASSEN" "${X264[@]}" "$T"
        echo "  $STAND s  Testbild $CALL"
    fi
    while IFS= read -r -d '' F; do
        case ${F,,} in
            *.png|*.jpg|*.jpeg|*.webp|*.bmp|*.gif)
                # ueber PIL nach PNG: liest auch webp und sehr grosse Bilder, nimmt bei gif das erste Bild
                python3 -c 'import sys; from PIL import Image; Image.open(sys.argv[1]).convert("RGB").save(sys.argv[2])' "$F" "$TMP/bild.png" \
                    || { echo "  uebersprungen (nicht lesbar): $(basename "$F")" >&2; continue; }
                teil; "${FF[@]}" -loop 1 -framerate 15 -t "$STAND" -i "$TMP/bild.png" "${FILTER[@]}" "${X264[@]}" "$T"
                echo "  $STAND s  $(basename "$F")" ;;
            *.mp4|*.mkv|*.mov|*.ts)
                teil; "${FF[@]}" -i "$F" "${FILTER[@]}" "${X264[@]}" "$T"
                echo "  $(ffprobe -v error -show_entries format=duration -of csv=p=0 "$T" | cut -d. -f1) s  $(basename "$F") (Video)" ;;
        esac
    done < <(find "$VERZ" -maxdepth 1 -type f -print0 | sort -z)
    [ "$N" -gt 0 ] || { echo "Keine Bilder oder Videos in $VERZ" >&2; exit 1; }
    "${FF[@]}" -f concat -safe 0 -i "$TMP/liste.txt" -c copy "$OUT"
else
    [ -n "$OUT" ] || OUT="$HIER/media/bake_${CALL}.mp4"
    if [ -n "$BILD" ]; then
        [ -f "$BILD" ] || { echo "Bild nicht gefunden: $BILD" >&2; exit 1; }
        QUELLE=$BILD
    else
        QUELLE="${OUT%.*}.png"; testbild "$QUELLE"; FILTER=(-vf "$EINPASSEN")   # das Testbild zeigt das Rufzeichen schon
    fi
    "${FF[@]}" -loop 1 -framerate 15 -t "$SEK" -i "$QUELLE" "${FILTER[@]}" "${X264[@]}" "$OUT"
fi

DAUER=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$OUT" | cut -d. -f1)
echo "Video: $OUT   ($DAUER s, ansehen: ffplay $OUT)"
# hoechste Symbolrate, bei der das ganze Video in die Flash-Partition passt (12,3 Mio. Symbole)
BAUD=""
for B in 333333 250000 125000 100000 50000 40000; do
    [ $((12300000 / B)) -ge "$DAUER" ] && { BAUD=$B; break; }
done
OUT=$(realpath "$OUT")
if [ "$DAUER" -le 25 ]; then
    AENDERN=(-v "$OUT" -s 0 -t "$((DAUER < 20 ? DAUER : 20))")
elif [ -n "$BAUD" ]; then
    AENDERN=(-v "$OUT" -s 0 -t "$DAUER" -b "$BAUD" -F "$([ $BAUD -ge 250000 ] && echo normal || echo short)")
    [ "$BAUD" = 333333 ] || echo "Hinweis: $DAUER s passen nur mit $BAUD S/s in den Flash (333 kS/s: hoechstens 36 s). Empfaenger auf $BAUD S/s stellen."
else
    echo "Achtung: $DAUER s passen auch mit 40 kS/s nicht in den Flash (hoechstens 307 s): weniger Bilder oder kuerzer mit -d." >&2
    exit 1
fi
if [ "$SCHREIBEN" = 1 ]; then
    echo "Baue den Loop und schreibe ihn in den C3:  ./bake.sh aendern ${AENDERN[*]}"
    exec "$HIER/bake.sh" aendern "${AENDERN[@]}"
fi
echo "Loop daraus bauen und schreiben:  ./bake.sh aendern ${AENDERN[*]}    (oder gleich mit -w)"

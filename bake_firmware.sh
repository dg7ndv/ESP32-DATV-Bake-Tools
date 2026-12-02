#!/bin/bash
# Schreibt eine neue Firmware in den C3. Vorher wird der ganze Flash (4 MB) gesichert.
# Einstellungen (NVS, 0x9000) und Loop (Partition "video", 0x110000) bleiben erhalten: aus dem Gesamtabbild (Adresse 0x0)
# werden nur Bootloader (0x0), Partitionstabelle (0x8000) und Programm (ab 0x10000) geschrieben, kein Erase.
#
#   ./bake_firmware.sh FIRMWARE.bin           Gesamtabbild, z. B. ESP32-DATV-SA-v0.3.0-sa.bin; fragt vor dem Schreiben
#   ./bake_firmware.sh -n FIRMWARE.bin        nur pruefen und zeigen, was geschrieben wuerde (der C3 bleibt unberuehrt)
#   ./bake_firmware.sh -y FIRMWARE.bin        ohne Rueckfrage (die Oberflaeche fragt selbst)
#   ./bake_firmware.sh -f FIRMWARE.bin        auch wenn die Partitionstabelle anders ist als im C3
#   ./bake_firmware.sh sichern                nur den Flash sichern (danach Neustart: die Bake laeuft wieder)
#   ./bake_firmware.sh zurueck SICHERUNG.bin  eine Sicherung komplett zurueckschreiben (4 MB ab 0x0)
#
# Sicherungen: sicherung/c3_MAC_JJJJMMTT-HHMMSS.bin
# Achtung: danach startet der C3 neu und die neue Firmware sendet sofort, eine frische mit ihren Vorgaben
# (ok1cdj/barisdinc: 2300,500 MHz, unterhalb des 13-cm-Bands). Antenne oder Abschluss anschliessen.
# Die Bake-Werkzeuge (Loop schreiben, an/aus) setzen die Stand-alone-Firmware von ok1cdj/barisdinc voraus.
set -e
source "$(dirname "$0")/bake_common.sh"

hilfe() { sed -n '2,/^set -e/p' "$0" | sed '$d; s/^# \{0,1\}//'; }

PROBE=0 JA=0 FORCE=0
while getopts nyfh o; do
    case $o in
        n) PROBE=1 ;; y) JA=1 ;; f) FORCE=1 ;;
        *) hilfe; exit 0 ;;
    esac
done
shift $((OPTIND - 1))
[ $# -gt 0 ] || { hilfe; exit 1; }

ESPTOOL=(esptool --chip esp32c3)
SICHER="$HIER/sicherung"
ARBEIT=$(mktemp -d)
trap 'rm -rf "$ARBEIT"' EXIT

frage() {                                                     # Rueckfrage im Terminal; ohne Terminal nur mit -y
    [ "$JA" = 1 ] && return 0
    [ -t 0 ] || { echo "Keine Rueckfrage moeglich: mit -y aufrufen." >&2; exit 1; }
    read -r -p "$1 Zum Fortfahren JA eingeben: " a
    [ "$a" = JA ] || { echo "Abgebrochen, nichts geschrieben."; exit 1; }
}

port_frei() {
    pruefe_port
    if BELEGT=$(fuser "$C3_PORT" 2>/dev/null) && [ -n "$BELEGT" ]; then
        echo "Port belegt (PID$BELEGT): erst die Sender-GUI / tx_dvbs.py stoppen." >&2
        exit 1
    fi
}

sichern() {                                                   # ganzer Flash -> sicherung/, Pfad in $SICHERUNG
    local mac
    mac=$(basename "$C3_PORT" | grep -oE '([0-9A-F]{2}:){5}[0-9A-F]{2}' | tr -d : || true)
    mkdir -p "$SICHER"
    SICHERUNG="$SICHER/c3_${mac:-unbekannt}_$(date +%Y%m%d-%H%M%S).bin"
    echo "Sichere den ganzen Flash (4 MB) nach ${SICHERUNG#"$HIER"/} ..."
    "${ESPTOOL[@]}" --port "$C3_PORT" --before default-reset --after no-reset read-flash 0 0x400000 "$SICHERUNG"
    [ "$(stat -c %s "$SICHERUNG")" = 4194304 ] || { echo "Sicherung unvollstaendig, nichts geschrieben." >&2; exit 1; }
}

neustart() {
    echo "Starte den C3 neu ..."
    "$HIER/c3_reset.sh" || echo "Die Firmware meldet keine Bake-Frequenz (andere Firmware, kein Loop oder Bake aus)."
}

# Prueft ein Gesamtabbild, zerlegt es in Bootloader / Partitionstabelle / Programm und vergleicht die Tabelle
# mit der im C3 (aus der Sicherung). Ausgabe: Klartext; Dateien boot.bin pt.bin app.bin in $2.
zerlege() {
    python3 - "$@" <<'EOF'
import struct
import sys

bild, ziel = sys.argv[1], sys.argv[2]
alt = sys.argv[3] if len(sys.argv) > 3 else None
d = open(bild, "rb").read()

def fehler(text):
    print("FEHLER: " + text)
    sys.exit(2)

def tabelle(b):
    """Eintraege der Partitionstabelle (32 Byte je Eintrag, Kennung AA 50)."""
    t = []
    for i in range(0, 0xC00, 32):
        e = b[i:i + 32]
        if e[:2] != b"\xaa\x50":
            break
        typ, sub, off, groesse = struct.unpack("<BBII", e[2:12])
        t.append((e[12:28].rstrip(b"\0").decode(errors="replace"), typ, sub, off, groesse))
    return t

if len(d) < 0x10000 + 0x100 or d[0] != 0xE9 or d[0x10000] != 0xE9:
    fehler("kein Gesamtabbild fuer Adresse 0x0 (Bootloader bei 0x0 und Programm bei 0x10000 erwartet)")
for name, off in (("Bootloader", 0), ("Programm", 0x10000)):
    chip = struct.unpack("<H", d[off + 12:off + 14])[0]
    if chip != 5:
        fehler(f"{name} ist nicht fuer den ESP32-C3 gebaut (Chip-ID {chip}, C3 = 5)")
pt = tabelle(d[0x8000:0x8C00])
if not pt:
    fehler("keine Partitionstabelle bei 0x8000")
app = [p for p in pt if p[1] == 0 and p[3] == 0x10000]
if not app:
    fehler("keine Programm-Partition bei 0x10000")
ende = app[0][3] + app[0][4]
inhalt = len(d.rstrip(b"\xff"))
if inhalt > ende:
    fehler(f"das Abbild reicht bis 0x{inhalt:X}, ueber die Programm-Partition (bis 0x{ende:X}) hinaus: wuerde den Loop ueberschreiben")

desc = d[0x10000 + 32:0x10000 + 32 + 256]                     # esp_app_desc_t hinter Abbild- und Segmentkopf
if struct.unpack("<I", desc[:4])[0] == 0xABCD5432:
    s = lambda a, b: desc[a:b].split(b"\0")[0].decode(errors="replace")
    print(f"Firmware: {s(48, 80)} {s(16, 48)}  (gebaut {s(96, 112)} {s(80, 96)}, ESP-IDF {s(112, 144)})")
print("Partitionen im Abbild:")
for name, typ, sub, off, groesse in pt:
    print(f"  {name:<10} 0x{off:06X}  {groesse // 1024:>5} KB")

open(f"{ziel}/boot.bin", "wb").write(d[:0x8000].rstrip(b"\xff") or b"\xff")
open(f"{ziel}/pt.bin", "wb").write(d[0x8000:0x9000])
open(f"{ziel}/app.bin", "wb").write(d[0x10000:inhalt])
print(f"Geschrieben wuerden: 0x0 Bootloader, 0x8000 Partitionstabelle, 0x10000 Programm ({(inhalt - 0x10000) // 1024} KB).")
print("Unberuehrt bleiben: 0x9000..0xFFFF (Einstellungen) und alles ab 0x{:X} (Loop).".format(ende))

if alt:
    a = open(alt, "rb").read()
    if tabelle(a[0x8000:0x8C00]) != pt:
        print("ANDERS: Die Partitionstabelle im C3 weicht ab. Einstellungen oder Loop passen dann evtl. nicht mehr.")
        for name, typ, sub, off, groesse in tabelle(a[0x8000:0x8C00]):
            print(f"  im C3: {name:<10} 0x{off:06X}  {groesse // 1024:>5} KB")
        sys.exit(3)
    print("Die Partitionstabelle stimmt mit der im C3 ueberein.")
EOF
}

case $1 in
    sichern)
        port_frei
        sichern
        neustart ;;
    zurueck)
        [ -f "$2" ] || { echo "Aufruf: $0 zurueck SICHERUNG.bin" >&2; exit 1; }
        [ "$(stat -c %s "$2")" = 4194304 ] || { echo "Keine 4-MB-Sicherung: $2" >&2; exit 1; }
        [ "$PROBE" = 1 ] && { echo "Wuerde $2 komplett ab 0x0 zurueckschreiben."; exit 0; }
        port_frei
        frage "Schreibt $(basename "$2") komplett zurueck (4 MB, Firmware, Einstellungen und Loop). Danach sendet der C3."
        "${ESPTOOL[@]}" --port "$C3_PORT" --before default-reset --after no-reset write-flash 0x0 "$2"
        neustart ;;
    *)
        [ -f "$1" ] || { echo "Datei nicht gefunden: $1" >&2; exit 1; }
        zerlege "$1" "$ARBEIT"
        [ "$PROBE" = 1 ] && { echo "Probelauf: nichts geschrieben."; exit 0; }
        port_frei
        sichern
        rc=0
        vergleich=$(zerlege "$1" "$ARBEIT" "$SICHERUNG") || rc=$?
        grep -E "ANDERS|im C3|stimmt|FEHLER" <<<"$vergleich" || true
        if [ "$rc" = 3 ] && [ "$FORCE" != 1 ]; then
            echo "Nichts geschrieben. Wenn es so gewollt ist: mit -f noch einmal aufrufen." >&2
            neustart
            exit 1
        fi
        frage "Schreibt $(basename "$1") in den C3 (Sicherung: ${SICHERUNG#"$HIER"/}). Danach sendet der C3."
        "${ESPTOOL[@]}" --port "$C3_PORT" --before default-reset --after no-reset write-flash \
            0x0 "$ARBEIT/boot.bin" 0x8000 "$ARBEIT/pt.bin" 0x10000 "$ARBEIT/app.bin"
        neustart
        echo "Fertig. Zurueck zur alten Firmware: ./bake_firmware.sh zurueck ${SICHERUNG#"$HIER"/}" ;;
esac

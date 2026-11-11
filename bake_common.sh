#!/bin/bash
# Gemeinsame Einstellungen der bake_*.sh-Skripte (wird per "source" eingebunden).
#   C3_PORT=/dev/ttyACM0 ./bake_schreiben.sh ...   diesen Port nehmen statt selbst zu suchen
#   C3_MAC=AA:BB:CC:DD:EE:FF ./bake_an.sh          bei mehreren eingesteckten ESP32: den mit dieser MAC
#   ATV_DIR=/pfad/zu/ESP32-ATV                     anderer Ort der ok1cdj-Werkzeuge

HIER=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ATV_DIR=${ATV_DIR:-$HOME/sdr/ESP32-ATV}
# Der ESP32 ueber seinen Namen unter /dev/serial/by-id (enthaelt die MAC): der bleibt gleich, egal ob er als
# ttyACM0, 1 oder 2 erscheint. Ohne C3_MAC gilt der erste gefundene.
c3_suche() { ls /dev/serial/by-id/usb-Espressif_USB_JTAG_serial_debug_unit_${C3_MAC:-*}-if00 2>/dev/null | head -n 1; }
C3_PORT_FEST=${C3_PORT:-}
C3_PORT=${C3_PORT:-$(c3_suche)}

pruefe_werkzeuge() {
    [ -f "$ATV_DIR/tx/make_flash_loop.py" ] || { echo "ESP32-ATV nicht gefunden: $ATV_DIR (ATV_DIR setzen)" >&2; exit 1; }
}

pruefe_port() {
    local i                                                   # nach einem Reset meldet sich der C3 erst neu am USB an
    for i in 1 2 3 4 5 6 7 8 9 10; do
        [ -n "$C3_PORT_FEST" ] || C3_PORT=$(c3_suche)
        [ -n "$C3_PORT" ] && [ -e "$C3_PORT" ] && break
        sleep 0.5
    done
    [ -n "$C3_PORT" ] && [ -e "$C3_PORT" ] || { echo "ESP32 nicht gefunden (steckt er? sonst C3_PORT=/dev/ttyACMx setzen)" >&2; exit 1; }
}

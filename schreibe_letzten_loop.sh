#!/bin/bash
# Schreibt die neueste Loop-Datei aus loops/ in den C3 und startet die Bake damit.
#
#   ./schreibe_letzten_loop.sh        schreiben
#   ./schreibe_letzten_loop.sh -n     nur zeigen, welche Datei es waere
HIER=$(cd "$(dirname "$0")" && pwd)
LOOP=$(ls -t "$HIER"/loops/*.bin 2>/dev/null | head -1)
[ -n "$LOOP" ] || { echo "Keine Loop-Datei in $HIER/loops" >&2; exit 1; }
echo "Neuester Loop: $LOOP  ($(date -r "$LOOP" '+%d.%m.%Y %H:%M'))"
[ "$1" = -n ] && exit 0
exec "$HIER/bake_schreiben.sh" "$LOOP"

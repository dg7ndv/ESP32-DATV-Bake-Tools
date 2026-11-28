#!/usr/bin/env bash
# Fernsteuerung der Bake-Oberflaeche (bake_gui.py) ueber ihre HTTP-API, von jedem Rechner im eigenen Netz.
#
#   ./bake_api.sh [-H RECHNER[:PORT]] BEFEHL [WERT ...]
#
#   status                     Zustand (JSON)
#   abfragen | an | aus        Bake abfragen / ein / aus, wartet bis fertig und zeigt das Protokoll
#   kanal N2                   QO-100-Kanal waehlen (W1..W3, N1..N14, 1..27)
#   set freq=2403.75 amp=300   Felder setzen: freq amp baud fec ablage sek verz call info
#   loops                      vorhandene Loops
#   schreiben loops/X.bin      Loop schreiben und starten (wartet bis fertig)
#   bauen | bauen_schreiben    Loop aus dem eingestellten Verzeichnis bauen (und schreiben)
#   log                        ganzes Protokoll
#   hilfe                      Befehlsliste der API
#
# Rechner: -H oder BAKE_API (Standard localhost:8120). Beispiel: ./bake_api.sh -H rechner kanal N2
set -euo pipefail

ZIEL=${BAKE_API:-localhost:8120}
if [[ ${1:-} == -H ]]; then ZIEL=$2; shift 2; fi
[[ $ZIEL == *:* ]] || ZIEL="$ZIEL:8120"
URL="http://$ZIEL"
BEFEHL=${1:-hilfe}
shift || true

hole() { curl -sS --max-time 15 "$@"; }
feld() { python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get(sys.argv[1], ""))' "$1"; }

warte() {                                   # bis das Skript fertig ist, neue Protokollzeilen zeigen
    local ab=$1 antwort
    while :; do
        sleep 1
        antwort=$(hole "$URL/log?ab=$ab")
        python3 -c 'import json,sys; print("\n".join(json.load(sys.stdin)["zeilen"]))' <<<"$antwort" | sed '/^$/d'
        ab=$(feld naechste <<<"$antwort")
        [[ $(hole "$URL/status" | feld laeuft) == False ]] && break
    done
    hole "$URL/status" | feld bake
}

case $BEFEHL in
    -h|--help) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    abfragen|an|aus|bauen|bauen_schreiben|schreiben)
        ab=$(hole "$URL/status" | feld log_zeilen)
        pfad=$BEFEHL; [[ $BEFEHL == schreiben ]] && pfad="schreiben/${1:?Loop-Datei angeben (siehe ./bake_api.sh loops)}"
        antwort=$(hole -X POST "$URL/$pfad")
        if [[ $(feld ok <<<"$antwort") != True ]]; then echo "Fehler: $(feld fehler <<<"$antwort")" >&2; exit 1; fi
        warte "$ab" ;;
    kanal) hole "$URL/kanal/${1:?Kanal angeben, z. B. N2}" ;;
    set)   [[ $# -gt 0 ]] || { echo "Felder angeben, z. B. set freq=2403.75" >&2; exit 1; }
           args=(); for a in "$@"; do args+=(--data-urlencode "$a"); done
           hole -G "${args[@]}" "$URL/set" ;;
    log)   hole "$URL/log" | python3 -c 'import json,sys; print("\n".join(json.load(sys.stdin)["zeilen"]))' ;;
    *)     hole "$URL/$BEFEHL" ;;
esac

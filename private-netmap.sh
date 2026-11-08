#!/bin/bash
# private-netmap.sh
#
# Draws a map of your private AllStar network in the style of the
# AllStarLink stats network map (Graphviz ovals and arrows).
#
# Run it on the HUB:   sudo bash private-netmap.sh
# Needs Graphviz:      sudo apt install graphviz
#
# It reads what is linked to the hub right now with "rpt nodes <hub>",
# then writes:
#     <OUTDIR>/networkmap.svg   the map
#     <OUTDIR>/networkmap.png   the same as a picture
#     <OUTDIR>/networkmap.html  a page that shows the map and refreshes
#
# Colours:
#     blue    the hub (centre of the map)
#     white   a node that is in your shared node list
#     pink    a node number that is linked but NOT in your list
#     yellow  a phone/app user (a callsign, not a node number)
#     grey    a node in your list that is offline (only if SHOW_OFFLINE=1)
#
# Optional labels file (/etc/asterisk/private_labels.txt), one per line:
#     1002|G4ABC|Birmingham repeater|-1.90 52.48
#     node|callsign|description|coordinates      (last two are optional)
#
# Limits: every linked node is drawn as connected to the hub. If someone links
# further nodes behind their own node, those show attached to the hub too,
# because the hub only reports a flat list. Drawing the real links needs
# link data from every node, which is how the public map gets its data.

HUB="${HUB:-1000}"
LOCAL_NODES="${LOCAL_NODES:-1000 1001}"
LISTFILE="${LISTFILE:-/var/lib/asterisk/private_extnodes}"
LABELS="${LABELS:-/etc/asterisk/private_labels.txt}"
OUTDIR="${OUTDIR:-/var/www/html}"
NAME="${NAME:-networkmap}"
SHOW_OFFLINE="${SHOW_OFFLINE:-0}"
ASTERISK="${ASTERISK:-asterisk}"

die() { echo "ERROR: $*" >&2; exit 1; }

command -v dot >/dev/null 2>&1 || die "Graphviz is not installed (sudo apt install graphviz)."
command -v "$ASTERISK" >/dev/null 2>&1 || die "asterisk command not found."
[ -d "$OUTDIR" ] || die "Output folder $OUTDIR does not exist. Set OUTDIR=/some/folder"
[ -w "$OUTDIR" ] || die "Cannot write to $OUTDIR. Run with sudo."

# ---- 1. What is linked to the hub right now --------------------------------
RAW=$("$ASTERISK" -rx "rpt nodes $HUB" 2>/dev/null) || die "Could not query Asterisk."

# Lines after the CONNECTED NODES header look like:  T1001, TG9WJP-P
# The first letter of each item is the link type, so it is stripped.
CONNECTED=$(printf '%s\n' "$RAW" | awk '
    /CONNECTED NODES/ { on=1; next }
    on {
        gsub(/[[:space:]]/, "")
        if ($0 == "") next
        n = split($0, a, ",")
        for (i = 1; i <= n; i++) {
            if (a[i] == "" || a[i] ~ /^</) continue
            print substr(a[i], 2)
        }
    }' | sort -u)

# ---- 2. Which numbers are "known" ------------------------------------------
declare -A KNOWN LINE2 COORD
for n in $LOCAL_NODES $HUB; do KNOWN[$n]=1; done
if [ -f "$LISTFILE" ]; then
    while read -r n; do KNOWN[$n]=1; done < <(
        sed -n -E 's/^[[:space:]]*([0-9]+)[[:space:]]*=.*/\1/p' "$LISTFILE")
fi

if [ -f "$LABELS" ]; then
    while IFS='|' read -r n call desc coords; do
        [[ "$n" =~ ^[[:space:]]*# ]] && continue
        n="${n//[[:space:]]/}"
        [ -z "$n" ] && continue
        call="${call#"${call%%[![:space:]]*}"}"; call="${call%"${call##*[![:space:]]}"}"
        desc="${desc#"${desc%%[![:space:]]*}"}"; desc="${desc%"${desc##*[![:space:]]}"}"
        LINE2[$n]="$call${desc:+ $desc}"
        COORD[$n]="$coords"
        KNOWN[$n]=1
    done < "$LABELS"
fi

clean() { local s="$1"; s="${s//\"/}"; s="${s//\\/}"; printf '%s' "$s"; }

label_for() {   # label_for <node>  -> text with \n line breaks for Graphviz
    local n="$1" out="Node $1"
    [ -n "${LINE2[$n]:-}" ] && out+="\\n$(clean "${LINE2[$n]}")"
    [ -n "${COORD[$n]:-}" ] && out+="\\n$(clean "${COORD[$n]}")"
    printf '%s' "$out"
}

# ---- 3. Build the graph ----------------------------------------------------
DOT=$(mktemp)
trap 'rm -f "$DOT" "$DOT".*' EXIT
NOW=$(date '+%Y-%m-%d %H:%M:%S')

{
    echo 'digraph G {'
    echo "  graph [labelloc=b, fontname=\"Times\", fontsize=10, label=\"Private network [surrounding node $HUB] status of $NOW\"];"
    echo '  node [shape=ellipse, fontname="Times", fontsize=9];'
    echo '  edge [arrowsize=0.7];'
    echo "  \"$HUB\" [style=filled, fillcolor=\"#8fd0f0\", label=\"$(label_for "$HUB")\"];"

    declare -A DRAWN
    DRAWN[$HUB]=1
    for n in $CONNECTED; do
        [ -n "${DRAWN[$n]:-}" ] && continue
        DRAWN[$n]=1
        if [[ "$n" =~ ^[0-9]+$ ]]; then
            if [ -n "${KNOWN[$n]:-}" ]; then
                echo "  \"$n\" [label=\"$(label_for "$n")\"];"
            else
                echo "  \"$n\" [style=filled, fillcolor=pink, label=\"$(label_for "$n")\\n(Not in list)\"];"
            fi
        else
            echo "  \"$n\" [style=filled, fillcolor=\"#fff4b8\", label=\"$(clean "$n")\\n(phone / app)\"];"
        fi
        echo "  \"$HUB\" -> \"$n\";"
    done

    if [ "$SHOW_OFFLINE" = "1" ]; then
        for n in "${!KNOWN[@]}"; do
            [ -n "${DRAWN[$n]:-}" ] && continue
            [[ " $LOCAL_NODES " == *" $n "* ]] && continue
            echo "  \"$n\" [style=\"dashed,filled\", fillcolor=\"#eeeeee\", fontcolor=\"#777777\", color=\"#999999\", label=\"$(label_for "$n")\\n(offline)\"];"
        done
    fi
    echo '}'
} > "$DOT"

# ---- 4. Render -------------------------------------------------------------
dot -Tsvg "$DOT" -o "$DOT.svg" || die "Graphviz failed to draw the SVG."
dot -Tpng -Gdpi=110 "$DOT" -o "$DOT.png" || die "Graphviz failed to draw the PNG."

cat > "$DOT.html" <<EOF
<!DOCTYPE html>
<html><head><meta charset="utf-8"><meta http-equiv="refresh" content="60">
<title>Private network map</title></head>
<body style="margin:0;background:#fff;text-align:center">
<img src="$NAME.svg" style="max-width:100%">
</body></html>
EOF

for ext in svg png html; do
    install -m 644 "$DOT.$ext" "$OUTDIR/$NAME.$ext"
done

echo "Map written: $OUTDIR/$NAME.html (also .svg and .png)"

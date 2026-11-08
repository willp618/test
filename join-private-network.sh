#!/bin/bash
# join-private-network.sh
#
# Sets up an ASL3 node to pull the private network's node list from GitHub.
#
# Usage:   sudo bash join-private-network.sh <your node number(s)>
# Example: sudo bash join-private-network.sh 1002
#
# What it does:
#   1. Backs up /etc/asterisk/rpt.conf
#   2. Installs /usr/local/sbin/update-private-nodes.sh (downloads the list)
#   3. Adds a cron job so the list refreshes every 15 minutes
#   4. Sets   node_lookup_method = file   in [general]
#   5. Adds   extnodefile = ...           under the [node-main](!) template
#
# What it does NOT do:
#   - It does not restart Asterisk. You do that yourself when nobody is connected.
#   - It does not create your node. Set that up first with:  sudo asl-menu
#
# To undo: copy the backup it prints back over /etc/asterisk/rpt.conf,
#          then delete /etc/cron.d/private-nodes

set -u

# ---- Settings (the network owner can change these) --------------------------
LIST_URL="https://raw.githubusercontent.com/willp618/test/refs/heads/main/private_nodes.conf"
HUB_NODE="1000"

# ---- Paths (override with environment variables only for testing) -----------
RPT="${RPT:-/etc/asterisk/rpt.conf}"
UPDATER="${UPDATER:-/usr/local/sbin/update-private-nodes.sh}"
CRON="${CRON:-/etc/cron.d/private-nodes}"
EXTFILE="${EXTFILE:-/var/lib/asterisk/private_extnodes}"

die() { echo "ERROR: $*" >&2; exit 1; }

# ---- Pre-flight checks (nothing is changed until these all pass) ------------
if [ "${ALLOW_NONROOT:-0}" != "1" ] && [ "$(id -u)" -ne 0 ]; then
    die "Run this with sudo."
fi

[ "$#" -ge 1 ] || die "Give your node number, e.g.  sudo bash $0 1002"

LOCAL=""
for n in "$@"; do
    [[ "$n" =~ ^1[0-9]{3}$ ]] || die "'$n' is not a private node number (1000-1999)."
    [ "$n" != "$HUB_NODE" ] || die "$HUB_NODE is the hub. Use your own node number."
    LOCAL="${LOCAL:+$LOCAL|}$n"
done

[ -f "$RPT" ] || die "$RPT not found. Is ASL3 installed?"
command -v curl >/dev/null 2>&1 || die "curl is not installed (sudo apt install curl)."
grep -q '^\[general\]' "$RPT" || die "No [general] section in $RPT. Not a stock ASL3 rpt.conf."
grep -q '^\[node-main\](!)' "$RPT" || die "No [node-main](!) template in $RPT. Not a stock ASL3 rpt.conf."

for n in "$@"; do
    if ! grep -qE "^$n[[:space:]]*=[[:space:]]*radio@127\.0\.0\.1" "$RPT"; then
        echo "WARNING: node $n is not set up in $RPT yet. Run 'sudo asl-menu' and add it."
    fi
done

# ---- Backup -----------------------------------------------------------------
BACKUP="$RPT.bak-$(date +%Y%m%d-%H%M%S)"
cp -p "$RPT" "$BACKUP" || die "Could not back up $RPT"
echo "Backed up $RPT to $BACKUP"

# ---- 1. The updater script --------------------------------------------------
cat > "$UPDATER" <<'EOF'
#!/bin/bash
URL="__URL__"
DEST="__DEST__"
LOCAL_NODES="__LOCAL__"

TMP=$(mktemp)
trap 'rm -f "$TMP" "$TMP.f" "$TMP.g"' EXIT

curl -fsS --max-time 20 "$URL" -o "$TMP" || exit 1
sed -i 's/\r$//; s/^[[:space:]]*//' "$TMP"
grep -qE '^1[0-9]{3}[[:space:]]*=' "$TMP" || exit 1
if grep -vE '^[[:space:]]*(;|$)' "$TMP" | grep -qvE '^1[0-9]{3}[[:space:]]*=[[:space:]]*radio@[^,]+,NONE[[:space:]]*$'; then
    echo "validation failed, keeping old list" >&2
    exit 1
fi

grep -vE "^($LOCAL_NODES)[[:space:]]*=" "$TMP" > "$TMP.f"
{ echo "[extnodes]"; cat "$TMP.f"; } > "$TMP.g"

if ! cmp -s "$TMP.g" "$DEST"; then
    install -o asterisk -g asterisk -m 644 "$TMP.g" "$DEST"
    echo "node list updated"
fi
EOF
sed -i "s#__URL__#$LIST_URL#; s#__DEST__#$EXTFILE#; s#__LOCAL__#$LOCAL#" "$UPDATER"
chmod 755 "$UPDATER"
echo "Installed $UPDATER"

# ---- 2. Cron job ------------------------------------------------------------
cat > "$CRON" <<EOF
*/15 * * * * root $UPDATER
EOF
chmod 644 "$CRON"
echo "Installed $CRON (runs every 15 minutes)"

# ---- 3. rpt.conf: lookup method ---------------------------------------------
if grep -qE '^node_lookup_method[[:space:]]*=' "$RPT"; then
    sed -i -E 's/^node_lookup_method[[:space:]]*=.*/node_lookup_method = file/' "$RPT"
else
    sed -i '/^\[general\]/a node_lookup_method = file' "$RPT"
fi

# ---- 4. rpt.conf: extnodefile in the node template ---------------------------
if grep -qE '^extnodefile[[:space:]]*=' "$RPT"; then
    if grep -qE "^extnodefile[[:space:]]*=.*$EXTFILE" "$RPT"; then
        echo "extnodefile is already set."
    else
        echo "WARNING: $RPT already has an extnodefile line pointing somewhere else."
        echo "         Edit it by hand and add ,$EXTFILE to the end of it."
    fi
else
    sed -i "/^\[node-main\](!)/a extnodefile = $EXTFILE" "$RPT"
fi

echo
echo "Changes made to $RPT:"
diff "$BACKUP" "$RPT"
echo

# ---- 5. First download ------------------------------------------------------
if "$UPDATER"; then
    if [ -f "$EXTFILE" ]; then
        echo "Node list downloaded to $EXTFILE"
    else
        echo "WARNING: the list is up to date but $EXTFILE does not exist."
    fi
else
    echo "WARNING: the first download failed. Check that this works in a browser:"
    echo "         $LIST_URL"
fi

cat <<EOF

Done. Next steps:

  1. When nobody is connected, restart Asterisk once:
        sudo systemctl restart asterisk

  2. After about 30 seconds, check the hub resolves:
        sudo asl-node-lookup $HUB_NODE
     You should see a line under RPT LOOKUP that starts with  radio@

  3. Ask the network owner to add your node number to the shared list.

  4. Link to the hub:
        sudo asterisk -rx "rpt fun ${1} *3${HUB_NODE}"

To undo:  sudo cp $BACKUP $RPT
EOF

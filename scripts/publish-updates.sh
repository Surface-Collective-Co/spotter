#!/bin/bash
# Puts dist/release/ (from scripts/release.sh) on the update server, so every Spotter picks it up.
# The zip goes up first and the feed last, so the feed never points at a file that isn't there yet.
set -euo pipefail
cd "$(dirname "$0")/.."

CONF="${SPOTTER_RELEASE_ENV:-$HOME/.config/spotter/release.env}"
# shellcheck source=/dev/null
[ -f "$CONF" ] && source "$CONF"
HOST="${SPOTTER_UPDATE_HOST:?Set SPOTTER_UPDATE_HOST (user@server for ssh) in $CONF}"
DIR="${SPOTTER_UPDATE_DIR:?Set SPOTTER_UPDATE_DIR (the folder on that server) in $CONF}"
PUBLIC_BASE="${SPOTTER_PUBLIC_BASE:?Set SPOTTER_PUBLIC_BASE (the public address of the server) in $CONF}"
RELAY_REGISTRATION="${SPOTTER_RELAY_REGISTRATION:-once}"
SRC=dist/release
[ -f "$SRC/appcast.xml" ] || { echo "No release in $SRC; run scripts/release.sh first."; exit 1; }
SSH=(ssh -o BatchMode=yes -o ConnectTimeout=10)
# docker compose reads these from the environment, and refuses any command (not just "up") without PUBLIC_BASE.
COMPOSE="cd $DIR && PUBLIC_BASE='$PUBLIC_BASE' RELAY_REGISTRATION='$RELAY_REGISTRATION' docker compose"

"${SSH[@]}" "$HOST" "mkdir -p $DIR/public/spotter $DIR/relay $DIR/relay-data"
# --inplace keeps the Caddyfile's inode, so the running container (a single-file mount) sees the change.
rsync -a --inplace -e "ssh -o BatchMode=yes" server/docker-compose.yml server/Caddyfile "$HOST:$DIR/"
# The relay (phones and Claude reaching a church's Spotter). Restart it only when it changed.
RELAY_CHANGED=$(rsync -a --itemize-changes -e "ssh -o BatchMode=yes" relay/relay.mjs "$HOST:$DIR/relay/")
rsync -a -e "ssh -o BatchMode=yes" "$SRC"/Spotter-*.zip "$SRC/Spotter.zip" "$HOST:$DIR/public/spotter/"
rsync -a -e "ssh -o BatchMode=yes" "$SRC/appcast.xml" "$SRC/version.json" "$HOST:$DIR/public/spotter/"
# Keep the five newest versioned zips; older ones are no longer offered.
"${SSH[@]}" "$HOST" "cd $DIR/public/spotter && ls -t Spotter-*-*.zip | tail -n +6 | xargs -r rm -f"
"${SSH[@]}" "$HOST" "$COMPOSE up -d --remove-orphans"
if [ -n "$RELAY_CHANGED" ]; then "${SSH[@]}" "$HOST" "$COMPOSE restart spotter-relay"; fi
"${SSH[@]}" "$HOST" "$COMPOSE exec -T spotter-updates caddy reload --config /etc/caddy/Caddyfile"
# The relay must answer through the public address before this counts as done.
for i in 1 2 3 4 5 6 7 8 9 10; do
  curl -fsS "$PUBLIC_BASE/relay/health" >/dev/null 2>&1 && break
  [ "$i" = 10 ] && { echo "The relay isn't answering at $PUBLIC_BASE/relay/health"; exit 1; }
  sleep 2
done
echo "Published $(cat "$SRC/version.json")"

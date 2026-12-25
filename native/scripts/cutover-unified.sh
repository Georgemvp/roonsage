#!/usr/bin/env bash
# Cutover runbook script to switch live traffic from Docker MediaSage (:5765)
# to the unified native RoonSage Analyzer.app (:5766/:5767 + optional alias :5765).
#
# DO NOT RUN AUTOMATICALLY. Review every step and run manually when ready.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
STAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP_DIR="$HOME/Backups/roonsage-unified-cutover-$STAMP"
ROONSAGE_DB="$HOME/Library/Application Support/RoonSage/library.db"
ANALYZER_DB="$HOME/Library/Application Support/RoonSageAnalyzer/analyzer.db"
MEDIASAGE_DB="${MEDIASAGE_DB:-$HOME/mediasage-docker/data/library_cache.db}"
VERSION="${1:?usage: cutover-unified.sh <version, e.g. 3.0.1>}"

echo "=== RoonSage Unified Cutover ($STAMP) ==="
echo "Backup folder: $BACKUP_DIR"
mkdir -p "$BACKUP_DIR"

echo "1) Backing up live SQLite databases (read-safe snapshots)..."
for pair in "library:$ROONSAGE_DB" "analyzer:$ANALYZER_DB" "mediasage:$MEDIASAGE_DB"; do
  name="${pair%%:*}"; src="${pair#*:}"
  if [[ -f "$src" ]]; then
    python3 -c "
import sqlite3
s = sqlite3.connect('file:${src}?mode=ro', uri=True)
d = sqlite3.connect('${BACKUP_DIR}/${name}.db')
s.backup(d); d.close(); s.close()
print('   backed up ${name}.db')
"
  fi
done

echo "2) Dry-run MediaSage migration preview..."
python3 "$REPO_ROOT/native/scripts/migrate-from-mediasage.py" --dry-run \
  --mediasage-db "$MEDIASAGE_DB" --target-db "$ROONSAGE_DB"

echo ""
read -r -p "Proceed to deploy new RoonSage Analyzer.app and migrate data? [y/N] " CONFIRM
[[ "$CONFIRM" == "y" || "$CONFIRM" == "Y" ]] || { echo "Aborted."; exit 0; }

echo "3) Settings (only those given as environment variables; the rest is on the web page under Instellingen)..."
set_default() { [[ -z "$3" ]] || defaults write com.roonsage.analyzer "$1" "$2" "$3"; }
set_default roon_playlist_dir -string "${ROON_PLAYLIST_DIR:-}"
set_default weather_lat -float "${WEATHER_LAT:-}"
set_default weather_lon -float "${WEATHER_LON:-}"
set_default listenbrainz_user -string "${LISTENBRAINZ_USER:-}"
set_default playlist_language -string "${PLAYLIST_LANGUAGE:-}"

echo "4) Deploying RoonSage Analyzer.app (updates the database on startup)..."
"$REPO_ROOT/native/scripts/deploy-analyzer-local.sh" "$VERSION"

echo "5) Migrating MediaSage history, schedules, mixes, moods & votes into library.db..."
python3 "$REPO_ROOT/native/scripts/migrate-from-mediasage.py" --apply \
  --mediasage-db "$MEDIASAGE_DB" --target-db "$ROONSAGE_DB"

echo "6) Enabling unified Webapp alias port :5765..."
defaults write com.roonsage.analyzer unified_web_port -int 5765

echo "7) Stopping Docker container 'mediasage' (so :5765 is free; container kept for rollback)..."
docker stop mediasage || true

echo "8) Restarting RoonSage Analyzer launch agent to bind :5765..."
launchctl bootout "gui/$(id -u)/nl.roonsage.analyzer" 2>/dev/null || true
for _ in $(seq 1 60); do
  pgrep -f "RoonSage Analyzer.app/Contents/MacOS/RoonSageAnalyzerApp" >/dev/null || break
  sleep 1
done
launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/nl.roonsage.analyzer.plist"
sleep 4

echo "9) Verifying unified endpoints..."
curl -sf http://127.0.0.1:5765/api/livez && echo ""
curl -sf http://127.0.0.1:5767/api/livez && echo ""
curl -sfI http://127.0.0.1:5765/ | head -n 5

cat <<'EOF'

=== Manual follow-up ===
- Switch the planned mixes on (web page, Automatisch). Only now: with both servers running every mix is made twice.
- Disable old statusdienst MediaSage dump/calibration copy job in ~/statusdienst (no longer needed; calibration & features run in-process).
- Verify Tailscale Serve on :5765 still points to 127.0.0.1:5765.
- Test iOS app: link Plex (fast local playback) and confirm server connection shows Mixen, Taste v2, Sonic Search & Roon zones.

=== Rollback ===
  docker start mediasage
  defaults delete com.roonsage.analyzer unified_web_port
  # Restore previous /Applications/RoonSage Analyzer.app.bak-* and DBs from Backup folder if needed.
EOF

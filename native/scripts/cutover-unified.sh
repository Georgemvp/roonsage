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
MEDIASAGE_DB="/Users/casper/mediasage-docker/data/library_cache.db"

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

echo "3) Deploying RoonSage Analyzer.app..."
"$REPO_ROOT/native/scripts/deploy-analyzer-local.sh" "3.0.0"

echo "4) Enabling unified Webapp alias port :5765..."
defaults write com.roonsage.server unified_web_port -int 5765

echo "5) Migrating MediaSage history, schedules, mixes, moods & votes into library.db..."
python3 "$REPO_ROOT/native/scripts/migrate-from-mediasage.py" --apply \
  --mediasage-db "$MEDIASAGE_DB" --target-db "$ROONSAGE_DB"

echo "6) Stopping Docker container 'mediasage' (so :5765 is free)..."
docker stop mediasage || true

echo "7) Restarting RoonSage Analyzer launch agent to bind :5765..."
launchctl kickstart -k "gui/$(id -u)/nl.roonsage.analyzer" || true
sleep 4

echo "8) Verifying unified endpoints..."
curl -sf http://127.0.0.1:5765/api/livez && echo ""
curl -sf http://127.0.0.1:5767/api/livez && echo ""
curl -sfI http://127.0.0.1:5765/ | head -n 5

cat <<'EOF'

=== Manual follow-up ===
- Disable old statusdienst MediaSage dump/calibration copy job in ~/statusdienst (no longer needed; calibration & features run in-process).
- Verify Tailscale Serve on :5765 still points to 127.0.0.1:5765.
- Test iOS app: link Plex (fast local playback) and confirm server connection shows Mixen, Taste v2, Sonic Search & Roon zones.

=== Rollback ===
  docker start mediasage
  defaults delete com.roonsage.server unified_web_port
  # Restore previous /Applications/RoonSage Analyzer.app.bak-* and DBs from Backup folder if needed.
EOF

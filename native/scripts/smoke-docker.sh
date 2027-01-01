#!/usr/bin/env bash
# Starts the Linux image on ports of our own choice and checks what no Swift test covers, because that code only
# exists on Linux: the port settings, the event stream, the analyzer actions, a real scan and a clean stop.
#   native/scripts/smoke-docker.sh <image>
set -euo pipefail
IMAGE="${1:?usage: smoke-docker.sh <image>}"
NAME="roonsage-smoke-$$"; WEB=18080; API=18081; TOKEN=smoke-test-token
MUSIC="$(mktemp -d)"; chmod 755 "$MUSIC"

cleanup() {
  local code=$?
  if (( code != 0 )); then echo "--- container log"; docker logs "$NAME" 2>&1 | tail -60 || true; fi
  docker rm -f "$NAME" >/dev/null 2>&1 || true
  rm -rf "$MUSIC" 2>/dev/null || true
  exit "$code"
}
trap cleanup EXIT
ok() { echo "✓ $*"; }
die() { echo "✗ $*" >&2; exit 1; }
# Up to $1 seconds until the rest of the command succeeds.
within() { local end=$((SECONDS + $1)); shift; until "$@"; do (( SECONDS < end )) || return 1; sleep 1; done; }
get() { curl -fsS -m 20 -H "X-RoonSage-Token: $TOKEN" "http://127.0.0.1:$WEB$1"; }
action() { curl -sS -m 20 -H "X-RoonSage-Token: $TOKEN" -H 'Content-Type: application/json' -d "$1" "http://127.0.0.1:$WEB/api/analyzer/action"; }
overview() { get /api/analyzer/overview | jq -e "$1" >/dev/null; }

docker run --rm --user "$(id -u):$(id -g)" --entrypoint ffmpeg -v "$MUSIC:/out" "$IMAGE" -v error -f lavfi -i 'sine=frequency=440:duration=5' \
  -metadata artist=Smoke -metadata title=Test -metadata album=Smoke /out/test.flac
chmod a+r "$MUSIC/test.flac"

# A data folder of root is what most people get on their first start: the image must say so in plain words.
refused="$(docker run --rm --tmpfs /data:uid=0,gid=0,mode=0755 "$IMAGE" 2>&1)" && die "starts with a data folder it cannot write to"
grep -q 'cannot write to its data folder' <<<"$refused" || die "no clear message about the data folder: $refused"
ok "explains a data folder that belongs to root"

docker run -d --name "$NAME" -p "$WEB:$WEB" -p "$API:$API" -v "$MUSIC:/music:ro" \
  -e ROONSAGE_PORT="$WEB" -e ROONSAGE_ANALYZER_PORT="$API" -e ROONSAGE_SHARE_TOKEN="$TOKEN" \
  -e ROONSAGE_ROON_HOST=127.0.0.1 -e ROONSAGE_AUTO_START=false "$IMAGE" >/dev/null

live() { curl -fsS -m 5 "http://127.0.0.1:$WEB/api/livez" >/dev/null 2>&1; }
within 90 live || die "the web app does not answer on ROONSAGE_PORT ($WEB)"
ok "web app answers on ROONSAGE_PORT"
overview ".share_port == $WEB and .feature_port == $API" || die "the overview reports other ports"
ok "overview reports both ports"
healthy() { [[ "$(docker inspect -f '{{.State.Health.Status}}' "$NAME")" == healthy ]]; }
within 90 healthy || die "Docker health check does not pass on a custom port"
ok "Docker health check passes"

for _ in 1 2 3; do
  curl -sN -m 4 -H "X-RoonSage-Token: $TOKEN" "http://127.0.0.1:$WEB/api/events" > "$MUSIC/events" || true
  grep -q '^event: ' "$MUSIC/events" || die "no event on /api/events"
done
closed() { [[ "$(docker logs "$NAME" 2>&1 | grep -c 'event stream closed')" -eq 3 ]] && docker logs "$NAME" 2>&1 | grep -q 'event stream closed (0 open)'; }
within 15 closed || die "closed event streams keep their subscription"
ok "event streams are cleaned up when the client leaves"

for stage in $(get /api/analyzer/overview | jq -r '.stages[] | select(.runnable) | .id'); do
  for act in stage_run stage_cancel; do
    reply="$(action "{\"action\":\"$act\",\"stage\":\"$stage\"}")"
    jq -e '.ok == true' <<<"$reply" >/dev/null || die "$act $stage: $reply"
  done
done
ok "every stage that is offered can be started and stopped"

action '{"action":"update_settings","bpm_min":70,"excerpt_seconds":30,"walker_concurrency":2}' >/dev/null
overview '.settings.bpm_min == 70 and .settings.excerpt_seconds == 30 and .settings.walker_concurrency == 2' || die "tuning values are not saved"
ok "tuning values are saved"

action '{"action":"start_pipeline"}' >/dev/null
scanned() { overview '.stats.total == 1 and .stats.loudness == 1'; }
within 90 scanned || die "the FLAC file was not analyzed"
ok "a FLAC file is analyzed"

docker stop -t 20 "$NAME" >/dev/null
code="$(docker inspect -f '{{.State.ExitCode}}' "$NAME")"
[[ "$code" == 0 ]] || die "exit code $code after docker stop"
ok "stops cleanly"

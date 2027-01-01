#!/bin/sh
# Starts roonsage-server after one plain check: can it write to its folders?
# On Linux a folder that Docker creates for a bind mount belongs to root, and the server runs as user 10001,
# so without this check it would stop with a database error that says little.
set -u

say() { printf '%s\n' "$*" >&2; }

writable() {
  # `touch` of a real file tells more than `test -w`: it also catches a read-only mount.
  probe="$1/.roonsage-write-test.$$"
  if touch "$probe" 2>/dev/null; then rm -f "$probe"; return 0; fi
  return 1
}

data="${ROONSAGE_DATA_DIR:-/data}"
playlists="${ROONSAGE_PLAYLIST_DIR:-/playlists}"

if ! writable "$data"; then
  say ""
  say "RoonSage cannot write to its data folder ($data), so it cannot start."
  say "The folder on this machine that is mounted there belongs to another user (often root)."
  say "Fix it once, then start again:"
  say "    sudo chown -R 10001:10001 ./data        (use the folder you mounted on $data)"
  say "Or let the container run as the owner of that folder: add 'user: \"<uid>:<gid>\"' to docker-compose.yml."
  say ""
  exit 1
fi

if [ -d "$playlists" ] && ! writable "$playlists"; then
  say ""
  say "RoonSage cannot write to the playlist folder ($playlists): playlists will not reach Roon until that is fixed."
  say "    sudo chown -R 10001:10001 <the folder you mounted on $playlists>"
  say "RoonSage keeps running."
  say ""
fi

say "RoonSage is starting. Phone apps cannot find a Docker server by themselves: in the app, type the address of"
say "this machine, for example http://<address of this machine>:${ROONSAGE_PORT:-5767}, or paste the pairing link shown below."

exec "$@"

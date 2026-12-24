import Foundation

/// The shell script that replaces the app after it has quit. Lives here, not in the app, so that a test can run it
/// against a real disk image.
///
/// Arguments: disk image, installed app, mount point, file for the reason of a failure, process id to wait for. The
/// installed app stays in place, and starts again, whatever goes wrong.
public enum UpdateInstallScript {

    /// The signature an update must carry. `codesign --verify` alone is not enough: it also accepts an app that
    /// anybody signed without a certificate. nil for a build without a developer signature (a local build).
    public static func requirement(team: String?) -> String? {
        guard let team, team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil else { return nil }
        return "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
    }

    /// `relaunch` is a shell command that may use `$DEST`.
    public static func make(requirement: String?, relaunch: String) -> String {
        """
        #!/bin/bash
        set -u
        DMG="$1"; DEST="$2"; MNT="$3"; RESULT="$4"; PID="$5"
        fail() {
          echo "$1" > "$RESULT"
          hdiutil detach "$MNT" -quiet -force 2>/dev/null
          rm -rf "$DEST.new"
          \(relaunch)
          exit 1
        }
        trusted() { codesign --verify --deep --strict\(requirement.map { " -R='\($0)'" } ?? "") "$1" >/dev/null 2>&1; }
        for _ in $(seq 1 40); do kill -0 "$PID" 2>/dev/null || break; sleep 0.1; done
        if kill -0 "$PID" 2>/dev/null; then kill "$PID" 2>/dev/null; sleep 0.5; kill -9 "$PID" 2>/dev/null; sleep 0.3; fi
        rm -rf "$MNT"; mkdir -p "$MNT"
        hdiutil attach "$DMG" -mountpoint "$MNT" -nobrowse -noautoopen -quiet || fail "the disk image is damaged"
        SRC="$MNT/$(basename "$DEST")"
        [ -d "$SRC" ] || fail "the disk image does not contain $(basename "$DEST")"
        trusted "$SRC" || fail "the signature is not from the developer of this app"
        rm -rf "$DEST.new"
        ditto "$SRC" "$DEST.new" || fail "no permission to write next to $DEST, or the disk is full"
        hdiutil detach "$MNT" -quiet -force
        trusted "$DEST.new" || fail "the copied app is damaged"
        rm -rf "$DEST.old"
        if [ -d "$DEST" ]; then mv "$DEST" "$DEST.old" || fail "no permission to replace $DEST"; fi
        mv "$DEST.new" "$DEST" || { [ -d "$DEST.old" ] && mv "$DEST.old" "$DEST"; fail "no permission to replace $DEST"; }
        rm -rf "$DEST.old"
        rm -f "$DMG"
        \(relaunch)
        """
    }
}

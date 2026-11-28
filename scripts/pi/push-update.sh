#!/bin/sh
# Sends SPARC files from this repo to the Pi and installs them with sparc-update, with no password.
# sparc-update keeps a backup, runs the Pi's tests, and puts the old files back if any test fails.
#
# Usage:  scripts/pi/push-update.sh controller/sparc_controller/tesla.py controller/tests/test_tesla.py ...
#         SPARC_PI=hetpi@192.168.5.71 scripts/pi/push-update.sh ...   (when sparc-pi5.local doesn't resolve)
#
# The Mac must reach the Pi over the network. When it can't (the Pi is on the "SPARC home" Wi-Fi), use
# Raspberry Pi Connect's remote shell instead:
#   1. put the bundle at ~/sparc-update.tar.xz on the Pi;
#   2. run: sudo sparc-update
#
# Setting up a new Pi (needs the Pi password once):
#   sudo install -o root -g root -m 755 sparc-update /usr/local/sbin/sparc-update
#   sudo visudo -cf sparc-update.sudoers && sudo install -o root -g root -m 440 sparc-update.sudoers /etc/sudoers.d/sparc-update
set -eu
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PI="${SPARC_PI:-hetpi@sparc-pi5.local}"
KEY="$HOME/.ssh/sparc_pi_ed25519"
[ $# -gt 0 ] || { echo "Usage: $0 controller/path/file.py ..."; exit 1; }
cd "$ROOT"
for f in "$@"; do
  case "$f" in
    controller/*) [ -f "$f" ] || { echo "Missing: $f"; exit 1; } ;;
    *) echo "Only files under controller/ can be sent: $f"; exit 1 ;;
  esac
done

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# Owner-only files on the Mac (iCloud copies are 600) go over as 644. sparc-update keeps the mode of
# each file it replaces either way.
python3 - "$TMP/sparc-update.tar.xz" "$@" <<'PY'
import sys, tarfile
out, files = sys.argv[1], sys.argv[2:]
with tarfile.open(out, 'w:xz', format=tarfile.USTAR_FORMAT) as tar:
    for f in files:
        info = tar.gettarinfo(f, arcname=f)
        info.uid = info.gid = 0; info.uname = info.gname = ''; info.mode = 0o644
        with open(f, 'rb') as fh:
            tar.addfile(info, fh)
PY

echo "Sending $# file(s) to $PI"
SSHOPTS="-o IdentitiesOnly=yes -o ConnectTimeout=8"
[ -f "$KEY" ] && SSHOPTS="$SSHOPTS -i $KEY"
scp -q $SSHOPTS "$TMP/sparc-update.tar.xz" "$PI:sparc-update.tar.xz"
# -n: never ask for a password; if the sudo rule is missing this fails instead of waiting.
ssh $SSHOPTS "$PI" 'set -o pipefail; sudo -n /usr/local/sbin/sparc-update 2>&1 | grep -v "unable to resolve host"'

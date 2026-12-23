#!/bin/bash
#
# Mirrors the Unraid flash drive into a directory on the ZFS pool, where
# Duplicati picks it up with the rest of /mnt/zfs/appdata and keeps its
# history. Cron runs it nightly; README.md beside it covers installing and
# restoring.
#
# The copy is plain files, so a restore is a copy back onto a new stick, and
# Duplicati deduplicates the nights where little changed. History comes from
# Duplicati alone: a stick that goes bad quietly gets mirrored too, so keep
# enough versions there to reach back past that.
#
# Settings come from .env beside the script, if it's there (see .env.example):
#   HC_PING_URL  a Healthchecks check: pinged with /start, then with the exit
#                status and the end of the log. Empty: no pings.
#   DEST         where the copy goes. Default /mnt/zfs/appdata/unraid-flash.
#   OWNER        uid:gid that owns the copy. Default 1000:1000, Duplicati's
#                PUID:PGID: the copy holds secrets, so only it may read it.
#
# Unraid mounts the flash without exec permission: run it as
# `bash flash-backup.sh`.

set -uo pipefail
umask 077

here=${BASH_SOURCE[0]%/*}
# shellcheck source=/dev/null
[ -r "$here/.env" ] && . "$here/.env"

SRC=/boot
DEST=${DEST:-/mnt/zfs/appdata/unraid-flash}
OWNER=${OWNER:-1000:1000}
HC_PING_URL=${HC_PING_URL:-}
LOCK=/var/run/flash-backup.lock
NOTIFY=/usr/local/emhttp/webGui/scripts/notify

# ping_hc <suffix> [curl args...]
ping_hc() {
  [ -n "$HC_PING_URL" ] || return 0
  local suffix=$1
  shift
  curl -fsS -m 10 --retry 3 -o /dev/null "$@" "$HC_PING_URL$suffix" \
    || echo "flash-backup: ping to Healthchecks failed" >&2
}

die() {
  echo "error: $*" >&2
  exit 1
}

backup() {
  # A dead or unmounted stick leaves /boot empty or missing. Mirroring that
  # with --delete would wipe the copy.
  mountpoint -q "$SRC" || die "$SRC is not mounted"
  [ -s "$SRC/bzroot" ] && [ -s "$SRC/config/ident.cfg" ] \
    || die "$SRC has no bzroot or config/ident.cfg: is it the flash drive?"

  # Without the pool, /mnt/zfs is a plain directory in RAM: a copy there
  # looks fine and is gone at the next reboot.
  [ -d "$DEST" ] || die "$DEST does not exist: create it as a dataset (README.md)"
  [ "$(findmnt -no TARGET --target "$DEST")" != / ] \
    || die "$DEST is on the root filesystem, in RAM: is the pool imported?"
  chown "$OWNER" "$DEST"
  chmod 700 "$DEST"

  # The stick is FAT: no owners or modes worth keeping, and mtimes in 2 s
  # steps. If rsync can't read a file it skips every deletion and exits 23,
  # so a failing stick fails the run instead of shrinking the copy. 24 means
  # files vanished while it ran, which is harmless.
  local rc=0
  rsync -rtp --modify-window=1 --chmod=D700,F600 --chown="$OWNER" \
    --delete --exclude='/System Volume Information/' --exclude='/.Trash-*/' \
    --itemize-changes "$SRC/" "$DEST/flash/" || rc=$?
  [ "$rc" -eq 0 ] || [ "$rc" -eq 24 ] || die "rsync of $SRC failed with exit $rc"

  # What the stick only holds in binary or not at all: which disk sat in which
  # slot (super.dat), the version, the pool layout. Compared by checksum so
  # an unchanged file keeps its mtime and Duplicati skips it.
  local state
  state=$(mktemp -d)
  cp /etc/unraid-version "$state/" || echo "warning: no /etc/unraid-version"
  cp /var/local/emhttp/disks.ini "$state/" || echo "warning: no disks.ini"
  zpool status -P >"$state/zpool-status.txt" || echo "warning: zpool status failed"
  zfs list -o name,mountpoint,used,avail,compression >"$state/zfs-list.txt" \
    || echo "warning: zfs list failed"
  rsync -rpc --chmod=D700,F600 --chown="$OWNER" --delete "$state/" "$DEST/state/" \
    || die "copying state to $DEST/state failed"
  rm -rf "$state"

  echo "ok: $SRC mirrored to $DEST"
}

log=$(mktemp)
trap 'rm -f "$log"' EXIT

ping_hc /start
exec 9>"$LOCK"
if flock -n 9; then
  (
    set -e
    backup
  ) >"$log" 2>&1
  rc=$?
else
  echo "error: an earlier run still holds $LOCK" >"$log"
  rc=1
fi

tail -n 100 "$log" | logger -t flash-backup
tail -c 10000 "$log" | ping_hc "/$rc" --data-binary @-

# Unraid's own notifications too, in case the monitor stack is what's down.
if [ "$rc" -ne 0 ] && [ -x "$NOTIFY" ]; then
  "$NOTIFY" -e "Flash backup" -s "Flash backup failed" -i alert \
    -d "$(grep -m1 '^error:' "$log" || tail -n1 "$log")"
fi
exit "$rc"

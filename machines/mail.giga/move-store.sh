#!/usr/bin/env bash
# Moves the mail store to a new dataset, encrypted with its key in setec. Used
# once for the plain store, and again for every new key. From dev.ldn; root's
# own shell is fish:
#
#   ssh root@mail-giga bash -s -- STEP [VERSION] <move-store.sh
#
#   copy   snapshot and copy. Mail stays up.
#   swap   stop mail, copy the rest, swap names, start mail closed to everyone.
#   open   let the world in, start the backups. Also after a reboot since swap.
#          No way back with `undo` after this; if it fails, `open` again.
#   undo   before `open`: back to the old store, whatever step failed.
#
# VERSION of the secret, for a key that is not active yet; else the active one.
# `open` always takes the active one.
#
# Closed means: only this host itself reaches the mail ports, and no mail goes
# out. So nothing is delivered that `undo` would lose or send twice.
#
# Every step stops at the first error, and goes on when the connection drops.
# The old store stays, read-only, as <dataset>-old; nothing here destroys data.
#
# TODO(kradalby): make this generic when a second store gets encrypted: move it
# beside modules/zfs-setec.nix, without the mail defaults, and with the blocked
# outgoing traffic (now TCP 25) as a setting.
set -Eeuo pipefail

# Overridden only to test it elsewhere.
: "${DS:=rpool/data/stalwart}"
: "${SECRET:=stalwart/giga/zfs-key}"
: "${SETEC_SERVER:=https://setec.dalby.ts.net}"
: "${UNITS:=stalwart.service stalwart-provision.service}"
: "${JOBS:=sanoid restic-backups-tjoda restic-backups-ldn restic-backups-jotta}"
: "${PORTS:=25, 443, 465, 993}"
NEW=$DS-new OLD=$DS-old
KEYFILE=/run/move-store.key
TABLE=move-store
VERSION=${2:-0}

# A lost connection must not end a step halfway: writes to it may fail.
trap '' PIPE HUP
# The key passes through here.
ulimit -c 0

say() { echo "== $*" || :; }
die() {
  echo "STOP: $*" >&2 || :
  exit 1
}
trap 'echo "FAILED at line $LINENO" >&2 || :' ERR

exec 9>/run/move-store.lock
flock -n 9 || die "another step still runs"
# After the lock: the file may belong to the step that has it.
trap 'rm -f "$KEYFILE"' EXIT

# Read once: a failed lookup stops the step instead of meaning "not there".
DATASETS=$(zfs list -Ho name -t filesystem)
has() { [[ $'\n'$DATASETS$'\n' == *$'\n'"$1"$'\n'* ]]; }
prop() { zfs get -Hpo value "$1" "$2"; }

key() {
  curl -fsS --max-time 20 -H 'Content-Type: application/json' -H 'Sec-X-Tailscale-No-Browsers: setec' \
    --data "{\"Name\":\"$SECRET\",\"Version\":$VERSION}" "$SETEC_SERVER/api/get" |
    sed 's/.*"Value": *"\([^"]*\)".*/\1/' | base64 -d
}
# Only one dataset is copied: a child would stay behind under $OLD.
no_children() {
  [ "$(zfs list -Hro name -t filesystem,volume "$DS")" = "$DS" ] || die "$DS has child datasets"
}
snapshots() { zfs list -Hd1 -t snapshot -o name -s createtxg "$1" | sed 's/.*@//'; }
same() {
  local a b
  a=$(prop guid "$1@$3")
  b=$(prop guid "$2@$3")
  [ -n "$a" ] && [ "$a" = "$b" ] || die "$1@$3 and $2@$3 differ"
  say "$1@$3 and $2@$3 are the same"
}

stop_all() {
  for j in $JOBS; do systemctl stop "$j.timer" "$j.service"; done
  # shellcheck disable=SC2086
  systemctl stop $UNITS
  systemctl stop "$(systemd-escape -p --suffix=mount "$MNT")"
  if mountpoint -q "$MNT"; then die "$MNT is still mounted"; fi
}
start_service() {
  # Else systemd refuses to start a unit again after a few quick tries.
  # shellcheck disable=SC2086
  systemctl reset-failed $UNITS || :
  # shellcheck disable=SC2086
  systemctl start $UNITS
  for u in $UNITS; do systemctl is-active -q "$u" || die "$u does not run"; done
  [ "$(findmnt -no SOURCE "$MNT")" = "$DS" ] || die "$MNT is not $DS"
}
start_jobs() { for j in $JOBS; do systemctl start "$j.timer"; done; }

closed() { nft list table inet "$TABLE" >/dev/null 2>&1; }
# Lasts over a deploy, not over a reboot.
close_mail() {
  nft -f - <<NFT
destroy table inet $TABLE
table inet $TABLE {
  chain input {
    type filter hook input priority -10;
    iifname != "lo" tcp dport { $PORTS } drop
  }
  chain output {
    type filter hook output priority -10;
    oifname != "lo" tcp dport 25 drop
  }
}
NFT
}
open_mail() {
  nft destroy table inet "$TABLE"
  if closed; then die "the firewall still blocks mail"; fi
}

copy() {
  ! has "$NEW" || die "$NEW exists: a move is half done. Check it, then destroy it by hand"
  ! has "$OLD" || die "$OLD exists: the last move is not cleaned up"
  no_children
  [ "$(findmnt -no SOURCE "$MNT")" = "$DS" ] || die "$MNT is not $DS"
  [ "$(prop available "$DS")" -gt $((3 * $(prop used "$DS"))) ] || die "not enough free space"
  (
    umask 077
    key >"$KEYFILE"
  )
  [ "$(tr -d '\n' <"$KEYFILE" | wc -c)" = 64 ] || die "no key from setec: check the grant and the version"

  snap=move-$(date +%s%N)
  zfs snapshot "$DS@$snap"
  # Not `send -R`: that refuses an encrypted store unless it keeps its old key.
  all=$(snapshots "$DS")
  oldest=$(head -n 1 <<<"$all")
  say "copying $DS, @$oldest to @$snap"
  zfs send "$DS@$oldest" | zfs receive -u -o encryption=aes-256-gcm -o keyformat=hex \
    -o "keylocation=file://$KEYFILE" -o canmount=noauto -o "mountpoint=$MNT" "$NEW"
  [ "$oldest" = "$snap" ] || zfs send -I "@$oldest" "$DS@$snap" | zfs receive -u "$NEW"
  zfs set keylocation=prompt "$NEW"
  same "$DS" "$NEW" "$snap"
  say "copied; mail was not touched. Next: swap"
}

swap() {
  has "$NEW" || die "no $NEW: run copy first"
  ! has "$OLD" || die "$OLD exists: already swapped"
  no_children
  first=$(snapshots "$NEW" | grep '^move-' | tail -n 1)
  same "$DS" "$NEW" "$first"
  [ "$(prop keystatus "$NEW")" = available ] || die "rebooted since copy: destroy $NEW and copy again"
  [ "$(prop "written@$first" "$NEW")" = 0 ] || die "$NEW was in use since: destroy it and copy again"
  key | zfs load-key -n -L prompt "$NEW"
  for u in $UNITS $JOBS; do systemctl cat "$u" >/dev/null; done

  say "mail goes down"
  close_mail
  stop_all
  stray=$(find "$MNT" -type f -print -quit)
  [ -z "$stray" ] || die "files on the root filesystem below $MNT"
  last=move-$(date +%s%N)
  zfs snapshot "$DS@$last"
  zfs send -I "@$first" "$DS@$last" | zfs receive -u "$NEW"
  same "$DS" "$NEW" "$last"
  zfs set readonly=on "$DS"
  [ "$(prop "written@$last" "$DS")" = 0 ] || die "$DS changed after the last copy"

  zfs set canmount=noauto "$DS"
  zfs rename -u "$DS" "$OLD"
  zfs rename -u "$NEW" "$DS"
  start_service
  say "mail runs from the new store, closed to everyone but this host"
  say "check the mail through an SSH tunnel. Then: open, or undo"
}

open() {
  if ! has "$DS" || ! has "$OLD"; then die "not swapped: nothing to open"; fi
  [ "$(prop encryptionroot "$DS")" = "$DS" ] || die "$DS is not encrypted"
  # The next boot gets the active key, whatever is loaded now.
  VERSION=0
  key | zfs load-key -n -L prompt "$DS" || die "the active key does not open $DS: activate its version first"
  if [ "$(prop keystatus "$DS")" != available ]; then key | zfs load-key -L prompt "$DS"; fi
  start_service
  open_mail
  start_jobs
  if [ "$(prop keystatus "$OLD")" = available ]; then zfs unload-key "$OLD"; fi
  say "open. $OLD is the old store, read-only"
}

undo() {
  # After `open`, or after a reboot, mail may have come in. Without $DS the swap
  # died between its renames, and nothing can have run.
  if has "$OLD" && has "$DS" && ! closed; then
    die "$DS may have new mail: undo would lose it. Use open"
  fi
  # Without $OLD nothing was renamed: only start again what `swap` stopped, also
  # when it failed because something would not stop.
  if has "$OLD"; then
    close_mail
    stop_all
    ! has "$DS" || zfs rename -u "$DS" "$NEW"
    zfs rename -u "$OLD" "$DS"
  fi
  zfs set readonly=off "$DS"
  start_service
  open_mail
  start_jobs
  say "back on the old store. Before another try: zfs destroy -r $NEW"
}

MNT=
for d in "$DS" "$OLD" "$NEW"; do
  if has "$d"; then
    MNT=$(prop mountpoint "$d")
    break
  fi
done
[ -n "$MNT" ] || die "no $DS"
case ${1-} in
  copy | swap | open | undo) "$1" ;;
  *) die "usage: copy | swap | open | undo, and a version" ;;
esac

#!/usr/bin/env bash
# Moves the mail store to a new dataset, encrypted with the active version of
# its key in setec. Used once for the plain store, and again for every new key.
# From dev.ldn; root's own shell is fish:
#
#   ssh root@mail-giga bash -s -- STEP <move-store.sh
#
#   copy   snapshot and copy. Mail stays up.
#   swap   stop mail, copy the rest, swap names, start mail closed to the internet.
#   open   let the internet in, start the backups. No way back with `undo` after this.
#   undo   before `open`: back to the old store, whatever step failed.
#
# Every step stops at the first error. The old store stays, read-only, as
# <dataset>-old; nothing here destroys data.
set -Eeuo pipefail

# Overridden only to rehearse on another machine.
: "${DS:=rpool/data/stalwart}"
: "${KEY:=secret stalwart/giga/zfs-key}"
: "${UNITS:=stalwart.service stalwart-provision.service}"
: "${JOBS:=sanoid restic-backups-tjoda restic-backups-ldn restic-backups-jotta}"
: "${WAN:=wan}"
: "${PORTS:=25, 443, 465, 993}"
NEW=$DS-new OLD=$DS-old
KEYFILE=/run/move-store.key

say() { echo "== $*"; }
die() {
  echo "STOP: $*" >&2
  exit 1
}
has() { zfs list -Ho name "$1" >/dev/null 2>&1; }
prop() { zfs get -Hpo value "$1" "$2"; }
trap 'rm -f "$KEYFILE"; echo "FAILED at line $LINENO" >&2' ERR
trap 'rm -f "$KEYFILE"' EXIT

# The newest snapshot of this move.
moved() { zfs list -Hd1 -t snapshot -o name -s createtxg "$1" | sed -n "s/.*@\(move-.*\)/\1/p" | tail -1; }
same() {
  [ "$(prop guid "$1@$3")" = "$(prop guid "$2@$3")" ] || die "$1@$3 and $2@$3 differ"
  say "$1@$3 and $2@$3 are the same"
}
stop_all() {
  for j in $JOBS; do systemctl stop "$j.timer" "$j.service"; done
  # shellcheck disable=SC2086
  systemctl stop $UNITS
  systemctl stop "$(systemd-escape -p --suffix=mount "$MNT")"
  if mountpoint -q "$MNT"; then die "$MNT is still mounted"; fi
  [ -z "$(find "$MNT" -type f -print -quit)" ] || die "files on the root filesystem below $MNT"
}
start_service() {
  # shellcheck disable=SC2086
  systemctl start $UNITS
  # shellcheck disable=SC2086
  systemctl is-active $UNITS
  [ "$(findmnt -no SOURCE "$MNT")" = "$DS" ] || die "$MNT is not $DS"
}
close_wan() {
  nft list table inet move-store >/dev/null 2>&1 && return
  nft -f - <<NFT
table inet move-store {
  chain input {
    type filter hook input priority -10;
    iifname "$WAN" tcp dport { $PORTS } drop
  }
}
NFT
}
open_wan() { nft delete table inet move-store 2>/dev/null || true; }
start_jobs() { for j in $JOBS; do systemctl start "$j.timer"; done; }

copy() {
  ! has "$NEW" || die "$NEW exists: a move is half done. Check it, then destroy it by hand"
  ! has "$OLD" || die "$OLD exists: the last move is not cleaned up"
  [ "$(findmnt -no SOURCE "$MNT")" = "$DS" ] || die "$MNT is not $DS"
  [ "$(prop available "$DS")" -gt $((3 * $(prop used "$DS"))) ] || die "not enough free space"
  (
    umask 077
    $KEY >"$KEYFILE"
  )
  [ "$(tr -d '\n' <"$KEYFILE" | wc -c)" = 64 ] || die "no key from setec: check the grant"

  snap=move-$(date +%s)
  zfs snapshot "$DS@$snap"
  # Snapshots cannot come along from an encrypted store without its old key.
  flags=
  [ "$(prop encryption "$DS")" != off ] || flags=-R
  say "copying $DS@$snap"
  # shellcheck disable=SC2086
  zfs send $flags "$DS@$snap" | zfs receive -u -o encryption=aes-256-gcm -o keyformat=hex \
    -o "keylocation=file://$KEYFILE" -o canmount=noauto -o "mountpoint=$MNT" "$NEW"
  zfs set keylocation=prompt "$NEW"
  same "$DS" "$NEW" "$snap"
  say "copied; mail was not touched. Next: swap"
}

swap() {
  has "$NEW" || die "no $NEW: run copy first"
  first=$(moved "$NEW")
  same "$DS" "$NEW" "$first"
  [ "$(prop keystatus "$NEW")" = available ] || die "rebooted since copy: destroy $NEW and copy again"
  [ "$(prop "written@$first" "$NEW")" = 0 ] || die "$NEW was in use since: destroy it and copy again"
  $KEY | zfs load-key -n -L prompt "$NEW"

  say "mail goes down"
  close_wan
  stop_all
  last=move-$(date +%s)
  zfs snapshot "$DS@$last"
  zfs send -I "@$first" "$DS@$last" | zfs receive -u "$NEW"
  same "$DS" "$NEW" "$last"
  zfs set readonly=on "$DS"
  [ "$(prop "written@$last" "$DS")" = 0 ] || die "$DS changed after the last copy"

  zfs set canmount=noauto "$DS"
  zfs rename -u "$DS" "$OLD"
  zfs rename -u "$NEW" "$DS"
  start_service
  say "mail runs from the encrypted store, closed to the internet"
  zfs list -t filesystem -o name,used,encryption,keylocation,keystatus,canmount,readonly,mounted -r "$(dirname "$DS")"
  say "check the mail over the tailnet. Then: open, or undo"
}

open() {
  has "$OLD" || die "no $OLD: nothing was swapped"
  [ "$(findmnt -no SOURCE "$MNT")" = "$DS" ] || die "$MNT is not $DS"
  [ "$(prop encryption "$DS")" = aes-256-gcm ] || die "$DS is not encrypted"
  open_wan
  start_jobs
  [ "$(prop keystatus "$OLD")" != available ] || zfs unload-key "$OLD"
  say "open. $OLD is the old store, read-only"
}

undo() {
  if has "$OLD" && ! nft list table inet move-store >/dev/null 2>&1; then
    die "the internet may have delivered mail to $DS: undo would lose it"
  fi
  close_wan
  stop_all
  if has "$OLD"; then
    # The swap may have died between its two renames.
    ! has "$DS" || zfs rename -u "$DS" "$NEW"
    zfs rename -u "$OLD" "$DS"
  fi
  zfs set readonly=off "$DS"
  start_service
  open_wan
  start_jobs
  say "back on the old store. Before another try: zfs destroy -r $NEW"
}

MNT=$(for d in "$DS" "$OLD" "$NEW"; do has "$d" && prop mountpoint "$d" && break; done)
case ${1-} in
  copy | swap | open | undo) "$1" ;;
  *) die "usage: copy | swap | open | undo" ;;
esac

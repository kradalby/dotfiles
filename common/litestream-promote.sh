#!/usr/bin/env bash
# See litestream.md. litestream.nix sets DATABASES.
set -euo pipefail

usage="usage: litestream-promote <database> <restore dir> [-takeover <fence holder>] [<flags of the database's check>]
       litestream-promote <database> -hold"
die() {
  echo "$1" >&2
  exit 1
}
name=${1:?$usage}
src=${2:?$usage}
shift 2
takeover=
extra=()
while [ "$#" -gt 0 ]; do
  case $1 in
    -takeover)
      takeover=${2:?$usage}
      shift 2
      ;;
    *)
      extra+=("$1")
      shift
      ;;
  esac
done
entry=$(jq -e --arg name "$name" '.[] | select(.name == $name)' "$DATABASES") ||
  die "unknown database $name (known: $(jq -r 'map(.name) | join(" ")' "$DATABASES"))"
get() { jq -er "$1" <<<"$entry"; }
get .promote >/dev/null ||
  die "$name cannot be promoted: its entry in my.litestream.databases does not set promote.units (common/litestream.md)"
path=$(get .path)
d=$(dirname "$path")
base=$(basename "$path")
fence=$(get .fence)
fences=$(jq -r '.[] | select(.promote) | .fence' "$DATABASES")
owner=$(get .promote.owner)
workDir=$(get .promote.workDir)
check=$(get .promote.check)
ready=$(get .promote.ready)
units=$(get '.promote.units[]')
mapfile -t units <<<"$units"
all=("${units[@]}" litestream)
if [ "$src" = -hold ] || [ -z "$check" ]; then
  [ "${#extra[@]}" = 0 ] || die "$usage"
fi

# Litestream serves every database, so one promotion at a time. Holds take it too
# (modules/headscales.nix), so none lands between the fence check and the fence.
lock=/run/litestream-promote.lock
(umask 077 && : >>"$lock")
exec 9<"$lock"
flock -n 9 || die "another promotion or a hold is running"

# Keeps everything down through reboots and switches. Renamed into place: never
# half written.
setFence() {
  local t
  t=$(mktemp "$d/.fenced.XXXXXX")
  echo "$1" >"$t"
  sync "$t"
  mv --no-copy -fT "$t" "$fence"
  sync "$d"
}
stopAll() {
  local u s
  systemctl stop -- "${all[@]}"
  for u in "${all[@]}"; do
    s=$(systemctl show -P ActiveState -- "$u")
    [ "$s" = inactive ] || [ "$s" = failed ] || die "$u is $s, not stopped"
  done
}

if [ "$src" = -hold ]; then
  [ -d "$d" ] || die "$d is missing"
  # An empty fence names no holder.
  if [ ! -s "$fence" ]; then setFence hold; fi
  stopAll
  echo "${all[*]} stopped; $fence holds: $(cat "$fence")"
  exit 0
fi

# First: it may be what notices an unmounted state filesystem.
if [ -n "$check" ]; then "$check" "${extra[@]}"; fi
[ -d "$d" ] && [ "$(stat -c %U:%G "$d")" = "$owner" ] || die "$d is missing or not owned by $owner"
[ "$(cat "$src/database")" = "$name" ] || die "$src was restored for $(cat "$src/database"), not $name"
for f in "$src"/db.sqlite-*; do
  if [ -e "$f" ]; then die "$f appeared since the restore; restore again"; fi
done
digest=$(cat "$src/db.sqlite.sha256")
[ "$(cd "$src" && sha256sum db.sqlite)" = "$digest" ] || die "$src/db.sqlite changed since it was restored"

# A fence is someone's hold: take it over only when named.
if [ -e "$fence" ]; then
  holder=$(cat "$fence")
  [ -n "$holder" ] ||
    die "$fence is empty, so it names no holder. If nobody works on $name: litestream-promote $name -hold, then promote with -takeover hold"
  [ -n "$takeover" ] && [ "$holder" = "$takeover" ] ||
    die "$name is fenced, held by: $holder. If that hold is yours to end, add: -takeover ${holder@Q}"
elif [ -n "$takeover" ]; then
  die "$name is not fenced; nothing to take over"
fi

# The next line would close it to everyone else.
[ ! "$workDir" -ef "$d" ] || die "workDir is the database's own directory"
install -d -m 0700 "$workDir"
work=$(mktemp -d "$workDir/$name-XXXXXX")
[ "$(stat -c %d "$d")" = "$(stat -c %d "$work")" ] ||
  die "$work is not on $d's filesystem: the swap would copy, not rename"
phase="staging the copy (nothing live changed)"
# Cleared once the new file is in place: promoting again is then no fix.
again=$(printf ' %q' litestream-promote "$name" "$src" "${extra[@]}")
staged=
state() {
  # A signal can land between the rename and clearing `again`.
  [ -z "$staged" ] || [ -e "$staged" ] || again=
  for u in "${all[@]}"; do echo "$u: $(systemctl show -P ActiveState -- "$u" || true)"; done
  if [ -e "$fence" ]; then
    holder=$(cat "$fence")
    echo "$fence holds: $holder."
    [ -z "$again" ] || echo "To run again:$again -takeover ${holder@Q}"
  elif [ -n "$again" ]; then
    echo "Not fenced. To run again:$again"
  fi
  ls -la "$d" || true
  ls -laR "$work" || true
}
# EXIT, not ERR: ERR does not fire for a failure inside a function.
trap '[ "$?" = 0 ] || { echo "Failed while $phase. Current state:" >&2; state >&2; }' EXIT
# Without it a signal can reach the EXIT trap with status 0.
trap 'exit 130' INT TERM

# Litestream writes the database through its group.
install -o "${owner%:*}" -g "${owner#*:}" -m 0660 "$src/db.sqlite" "$work/db.sqlite"
[ "$(cd "$work" && sha256sum db.sqlite)" = "$digest" ]
sync "$work/db.sqlite"

phase="fencing and stopping (nothing moved; the fence may not be written; the units may still run)"
setFence "$work"
stopAll

phase="swapping files (fenced, all stopped; $work/old holds what moved; the new file may be in place)"
# Never opened: a checkpoint could truncate a damaged WAL. Main first and as a link:
# tmpfiles would create an empty one at a missing path. Litestream's local state
# describes the old database, so it goes too.
# old/ exists only from here on: the rollback reads that (litestream.md).
staged=$work/db.sqlite
mkdir "$work/old"
if [ -e "$path" ]; then ln -T "$path" "$work/old/$base"; fi
for f in "$base-wal" "$base-shm" "$base-journal" ".$base-litestream"; do
  if [ -e "$d/$f" ]; then mv --no-copy -T "$d/$f" "$work/old/$f"; fi
done
mv --no-copy -fT "$staged" "$path"
again=
sync "$path" "$d" "$work/old" "$work" "$workDir"
# The units' own fence checks would refuse the start.
phase="removing the fence (new database in place; the fence may be gone)"
rm "$fence"
sync "$d"

phase="starting ${units[*]} (unfenced, new database in place; this run has not started Litestream)"
# One deadline for start, probes and pauses.
# shellcheck disable=SC2016
timeout -k 5 120 "$BASH" -c '
  ready=$1
  shift
  active() {
    for u in "$@"; do [ "$(systemctl show -P ActiveState -- "$u")" = active ] || return 1; done
  }
  systemctl start -- "$@" || exit
  until active "$@" && "$BASH" -c "$ready" >/dev/null 2>&1; do sleep 2; done
' _ "$ready" "${units[@]}" &
waiter=$!
# timeout has its own process group: Ctrl-C would not reach it.
trap 'kill "$waiter" 2>/dev/null || true; exit 130' INT TERM
wait "$waiter" || die "${units[*]} did not start and get ready within 120 s"
trap 'exit 130' INT TERM
echo "${units[*]} ready. The old files are in $work/old; keep them until a fresh restore matches."
# Only now: Litestream ships whatever is at the path.
held=
while read -r f; do
  if [ -e "$f" ]; then held="$held $f"; fi
done <<<"$fences"
if [ -n "$held" ]; then
  echo "Litestream stays stopped: still fenced:$held. Start it once none is."
  exit 0
fi
phase="starting Litestream (new database in place; Litestream may be running)"
systemctl start litestream
sleep 5
for u in "${all[@]}"; do
  [ "$(systemctl show -P ActiveState -- "$u")" = active ] || die "$u is not active"
done
echo "Promoted $name: ${all[*]} active."
echo "Replication is not verified: check with a fresh litestream-restore $name."

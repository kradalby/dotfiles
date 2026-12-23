#!/usr/bin/env bash
# See litestream.md. litestream.nix sets DATABASES, LITESTREAM_YML and SECRET_ENV.
set -euo pipefail

usage="usage: litestream-restore <database> [-timestamp <RFC3339> | -txid <id>]"
die() {
  echo "$1" >&2
  exit 1
}
name=${1:?$usage}
# Against the config: the live database may be gone.
entry=$(jq -e --arg name "$name" '.[] | select(.name == $name)' "$DATABASES") ||
  die "unknown database $name (known: $(jq -r 'map(.name) | join(" ")' "$DATABASES"))"
# No other flag: it could pick another replica. Litestream reads an empty
# value, txid 0 and Go's zero time as latest.
case "$#:${2:-}" in
  1:) selector=() ;;
  3:-txid) [[ $3 =~ [1-9a-fA-F] ]] || die "$usage" ;;
  3:-timestamp) [ -n "$3" ] && [ "$(date -d "$3" +%s)" -gt 0 ] || die "$usage" ;;
  *) die "$usage" ;;
esac
if [ "$#" = 3 ]; then selector=("$2" "$3"); fi
path=$(jq -r .path <<<"$entry")
summary=$(jq -r .summary <<<"$entry")

out=$(mktemp -d "/root/litestream-restore-$name-XXXXXX")
db=$out/db.sqlite
systemd-run --quiet --wait --pipe -p EnvironmentFile="$SECRET_ENV" \
  "$(command -v litestream)" restore -json -config "$LITESTREAM_YML" -integrity-check full "${selector[@]}" \
  -o "$db" "$path" >"$out/restore.json"
# One JSON document whose txid is ltx's "%016x" string, not zero.
txid=$(jq -sr 'select(length == 1) | .[0].txid | strings | select(length == 16)' "$out/restore.json" || true)
[[ $txid =~ ^[0-9a-f]{16}$ && $txid =~ [1-9a-f] ]] || die "$out/restore.json names no restored transaction"
# SQLite opens a missing or empty file as a valid empty database.
[ -s "$db" ] || die "$db is missing or empty"
q() { sqlite3 -bail -batch -init /dev/null "$@"; }
# Promotion moves this one file. A checkpoint that could not finish returns a
# row, not an error.
r=$(q "$db" 'PRAGMA wal_checkpoint(TRUNCATE);')
IFS='|' read -r busy log moved <<<"$r"
[ "$busy" = 0 ] && [ "$log" = "$moved" ] ||
  die "checkpoint of $db incomplete (busy|log|checkpointed: $r)"
[ ! -e "$db-wal" ] || die "$db-wal is still there; not a self-contained database"
q "$db" 'PRAGMA integrity_check;' | grep -qx ok
# Not -readonly: that leaves a -wal behind, which promotion refuses.
if [ -n "$summary" ]; then summary=$(q -header -column "$db" 'PRAGMA query_only=1;' "$summary"); fi
echo "$name" >"$out/database"
echo "${selector[*]:-latest}" >"$out/selector"
(cd "$out" && sha256sum db.sqlite >db.sqlite.sha256)
echo "Restored $name at ${selector[*]:-latest} (txid $txid) to $out (integrity ok). Nothing live has changed."
if [ -n "$summary" ]; then echo "$summary"; fi
if jq -e .promote <<<"$entry" >/dev/null; then
  echo "Compare with what the database should hold, then: litestream-promote $name $out"
fi

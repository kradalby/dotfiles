#!/usr/bin/env bash
set -euo pipefail

runtime=$1
case "$2" in
  create)
    umask 077
    record=$(headscale api keys create --expiry 48h --output json)
    jq -er '.id | select(test("^[1-9][0-9]*$"))' <<<"$record" >"$runtime/key-id"
    jq -er '.key | select(test("^hskey-api-[A-Za-z0-9_-]+$")) | "proxy_set_header Authorization \"Bearer \(.)\";"' \
      <<<"$record" >"$runtime/authorization.conf"
    ;;
  revoke)
    if [[ -s $runtime/key-id ]]; then
      headscale api keys delete "$(cat "$runtime/key-id")" --force >/dev/null
      rm -f -- "$runtime/key-id" "$runtime/authorization.conf"
    fi
    ;;
esac

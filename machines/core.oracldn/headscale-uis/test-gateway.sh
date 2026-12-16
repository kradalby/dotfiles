#!/usr/bin/env bash
set -euo pipefail

api=$1
runtime=$2
ingress=/run/headscale-uis/ingress
host=headscale-munmun.dalby.ts.net
socket=$ingress/headscale-munmun.sock
users=http://$host/api/v1/user

status() {
  local expected=$1 actual
  shift
  actual=$(curl -sS -o /dev/null -w '%{http_code}' "$@")
  [[ $actual == "$expected" ]] || {
    echo "Expected HTTP $expected, got $actual" >&2
    exit 1
  }
}

status 401 "$api/api/v1/user"
status 404 "$api/api/v1/config" -K "$runtime/test-auth.curl"
status 401 --unix-socket "$socket" "$users"
status 401 --unix-socket "$socket" "$users" -H 'Authorization: Bearer invalid'
status 200 --unix-socket "$socket" "$users" -K "$runtime/test-auth.curl"
status 421 --unix-socket "$socket" "$users" -H 'Host: headscale-web.dalby.ts.net'
status 403 --unix-socket "$socket" "$users" -H 'Sec-Fetch-Site: cross-site'
status 200 --unix-socket "$socket" "http://$host/" \
  -H 'Sec-Fetch-Site: cross-site' -H 'Sec-Fetch-Mode: navigate' -H 'Sec-Fetch-Dest: document'
status 403 --unix-socket "$socket" "$users" -H 'Origin: https://headscale-web.dalby.ts.net'
status 403 --unix-socket "$socket" "$users" -X POST -H 'Content-Type: application/json' --data '{"name":"rejected"}'
status 404 --unix-socket "$socket" "http://$host/ts2021"
status 404 --unix-socket "$socket" "http://$host/api/headscale/v0/users"
status 403 --unix-socket "$ingress/headscale-yoofi.sock" 'http://headscale-yoofi.dalby.ts.net/api/v1/user'

policy=http://$host/api/v1/policy
status 200 --unix-socket "$socket" "$policy/check" -K "$runtime/test-auth.curl" \
  -H "Origin: https://$host" -H 'Content-Type: application/json' --data '{"policy":"{\"acls\":[]}"}'
status 400 --unix-socket "$socket" "$policy/check" -K "$runtime/test-auth.curl" \
  -H "Origin: https://$host" -H 'Content-Type: application/json' --data '{"policy":"malformed"}'
status 400 --unix-socket "$socket" "$policy" -K "$runtime/test-auth.curl" -X PUT \
  -H "Origin: https://$host" -H 'Content-Type: application/json' --data '{"policy":"{\"acls\":[]}"}'

[[ ! -e /run/headscale-uis/api.sock ]]
[[ ! -e /run/headscale-ui-key ]]
if runuser -u nobody -- curl -fsS --unix-socket "$socket" "http://$host/" 2>/dev/null; then
  echo 'Unprivileged local process reached a VIP socket' >&2
  exit 1
fi

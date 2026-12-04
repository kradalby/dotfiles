#!/usr/bin/env bash
set -euo pipefail

# The test receives a disposable Headscale and the production gateway config.
api=$1
first=$2
second=$3
first_host=$4
second_host=$5

request() {
  local socket=$1 host=$2
  shift 2
  curl --silent --show-error --unix-socket "$socket" -H "Host: $host" "$@"
}

status() {
  local expected=$1 actual
  shift
  actual=$(request "$@" -o /dev/null -w '%{http_code}')
  [[ $actual == "$expected" ]] || {
    echo "Expected $expected, got $actual for $*" >&2
    exit 1
  }
}

[[ $(curl -sS -o /dev/null -w '%{http_code}' "$api/api/v1/user") == 401 ]]
status 421 "$first" "$second_host" "http://$second_host/api/v1/user"
status 403 "$first" "$first_host" "http://$first_host/api/v1/user" -H 'Sec-Fetch-Site: cross-site'
status 200 "$first" "$first_host" "http://$first_host/" \
  -H 'Sec-Fetch-Site: cross-site' -H 'Sec-Fetch-Mode: navigate' -H 'Sec-Fetch-Dest: document'
status 403 "$first" "$first_host" "http://$first_host/api/v1/user" -H "Origin: https://$second_host"
status 403 "$first" "$first_host" "http://$first_host/api/v1/user" -X POST -H 'Content-Type: application/json' --data '{"name":"rejected"}'
request "$first" "$first_host" "http://$first_host/api/v1/apikey" \
  -H "Origin: https://$first_host" -H 'Content-Type: application/json' --data '{}' |
  jq -e '.apiKey | startswith("hskey-api-")' >/dev/null
status 404 "$first" "$first_host" "http://$first_host/ts2021"
status 404 "$first" "$first_host" "http://$first_host/api/headscale/v0/users"
status 200 "$first" "$first_host" "http://$first_host/api/v1/policy/check" \
  -H "Origin: https://$first_host" -H 'Content-Type: application/json' --data '{"policy":"{\"acls\":[]}"}'
status 400 "$first" "$first_host" "http://$first_host/api/v1/policy/check" \
  -H "Origin: https://$first_host" -H 'Content-Type: application/json' --data '{"policy":"malformed"}'
status 400 "$first" "$first_host" "http://$first_host/api/v1/policy" -X PUT \
  -H "Origin: https://$first_host" -H 'Content-Type: application/json' --data '{"policy":"{\"acls\":[]}"}'

request "$first" "$first_host" "http://$first_host/api/v1/user" \
  -H "Origin: https://$first_host" -H 'Content-Type: application/json' \
  -H 'Authorization: Bearer browser-placeholder' --data '{"name":"shared-ui-state"}' |
  jq -e '.user.name == "shared-ui-state"' >/dev/null
request "$second" "$second_host" "http://$second_host/api/v1/user" |
  jq -e 'any(.users[]; .name == "shared-ui-state")' >/dev/null
request "$second" "$second_host" "http://$second_host/api/v1/policy" |
  jq -e '.policy | type == "string"' >/dev/null

auth_id=hskey-authreq-0123456789abcdef01234567
request "$first" "$first_host" "http://$first_host/api/v1/debug/node" \
  -H "Origin: https://$first_host" -H 'Content-Type: application/json' \
  --data "{\"user\":\"shared-ui-state\",\"name\":\"shared-router\",\"key\":\"$auth_id\"}" |
  jq -e '.node.name == "shared-router"' >/dev/null
node_id=$(request "$first" "$first_host" "http://$first_host/api/v1/node/register?user=shared-ui-state&key=$auth_id" \
  -H "Origin: https://$first_host" -X POST | jq -er '.node.id')
request "$second" "$second_host" "http://$second_host/api/v1/node/$node_id/approve_routes" \
  -H "Origin: https://$second_host" -H 'Content-Type: application/json' \
  --data '{"routes":["192.0.2.0/24"]}' |
  jq -e '.node.approvedRoutes == ["192.0.2.0/24"]' >/dev/null
request "$first" "$first_host" "http://$first_host/api/v1/node/$node_id" |
  jq -e '.node.approvedRoutes == ["192.0.2.0/24"]' >/dev/null

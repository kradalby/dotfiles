#!/usr/bin/env bash
set -euo pipefail

app=$1
gateway=$2
host=$3
addr=$4
upstream=$5
credentials=$6
key=$credentials/headscale-api-key
password=$credentials/$app-password
stamp=$credentials/$app-connection
umask 077

step="read connection credentials"
trap 'printf "%s: could not %s\n" "$app" "$step" >&2' ERR
fingerprint=$({
  printf '%s\n' "$upstream"
  cat "$key"
} | sha256sum)

request() {
  local method=$1 route=$2
  shift 2
  # The listener firewall allows connections from the gateway UID.
  setpriv --reuid "$gateway" --regid "$gateway" --clear-groups \
    curl --disable --fail --silent --show-error --noproxy '*' --max-time 10 \
    --request "$method" --header "Host: $host" --header 'X-Forwarded-Proto: https' \
    "$@" "http://$addr$route"
}

config() {
  printf '%s = ' "$1"
  printf '%s' "$2" | jq -Rs .
}

expect() {
  if ! jq -e "$1" >/dev/null 2>&1 <<<"$reply"; then
    printf '%s: unexpected response\n' "$step" >&2
    return 1
  fi
}

ensure_password() {
  if [[ ! -s $password ]]; then
    {
      openssl rand -hex 24 | tr -d '\n'
      printf 'Aa#'
    } >"$password.new"
    mv "$password.new" "$password"
  fi
}

case "$app" in
  headcontrol) status=/setup ;;
  headscale-panel) status=/panel/api/v1/setup/status ;;
  headscale-yoofi) status=/api/backend/md-checker ;;
  *) exit 2 ;;
esac
step="read native setup status"
reply=$(request GET "$status" --retry 30 --retry-delay 1 --retry-connrefused --retry-max-time 30 --write-out '%{http_code}')
code=${reply: -3}
reply=${reply:0:-3}
case "$app" in
  headcontrol)
    [[ $code == 200 || $code == 302 ]]
    initialized=false
    if [[ $code == 302 ]]; then
      initialized=true
    fi
    ;;
  headscale-panel)
    expect '.code == 0 and (.data.initialized | type == "boolean")'
    initialized=$(jq -r '.data.initialized' <<<"$reply")
    ;;
  headscale-yoofi)
    expect '.status == 200 and .data.backend_err == false and (.data.is_setup | type == "boolean")'
    initialized=$(jq -r '.data.is_setup | not' <<<"$reply")
    ;;
esac
# A Yoofi login replaces the active session.
if [[ $initialized == true && -f $stamp && $(<"$stamp") == "$fingerprint" ]]; then
  exit 0
fi

case "$app" in
  headcontrol)
    route=/api/save-settings
    if [[ $initialized == true ]]; then
      route=/api/update-settings
    fi
    step="save the Headscale connection"
    reply=$(
      config data-urlencode "api_key=$(<"$key")" |
        request POST "$route" --config - --data-urlencode "base_url=$upstream" --write-out '%header{hx-redirect}'
    )
    [[ $reply == / || $reply == *'Settings saved successfully!'* ]]
    ;;
  headscale-panel)
    prefix=/panel/api/v1
    if [[ $initialized != true ]]; then
      step="initialize Panel"
      token=$(jq -er '.data.init_token | select(length > 0)' <<<"$reply")
      ensure_password
      reply=$(
        {
          config header "X-Setup-Init-Token: $token"
          config data "$(jq -cn --arg url "$upstream" --rawfile key "$key" --rawfile password "$password" \
            '{headscale_api_addr:$url, api_key:$key, enable_tls:false, username:"admin", password:$password}')"
        } | request POST "$prefix/setup/init" --config - --header 'Content-Type: application/json'
      )
      expect '.code == 0'
    else
      step="log in to Panel with the stored admin password"
      reply=$(jq -cn --rawfile password "$password" '{username:"admin", password:$password}' |
        request POST "$prefix/auth/login" --header 'Content-Type: application/json' --data-binary @-)
      expect '.code == 0 and (.data.token | type == "string")'
      token=$(jq -r '.data.token' <<<"$reply")
      step="update the Headscale connection"
      reply=$(
        {
          config header "Authorization: Bearer $token"
          config data "$(jq -cn --arg url "$upstream" --rawfile key "$key" '{api_addr:$url, api_key:$key, insecure:true}')"
        } | request PUT "$prefix/system/config/connection" --config - --header 'Content-Type: application/json'
      )
      expect '.code == 0'
    fi
    ;;
  headscale-yoofi)
    route=/api/backend/login
    step="log in to Yoofi with the stored admin password"
    if [[ $initialized != true ]]; then
      step="initialize Yoofi"
      ensure_password
      route=/api/backend/new-default-admin
    fi
    reply=$(jq -cn --rawfile password "$password" '{username:"admin", password:$password}' |
      request POST "$route" --header 'Content-Type: application/json' --data-binary @-)
    expect '.status == 200 and .data.success == true and (.data.token | type == "string")'
    token=$(jq -r '.data.token' <<<"$reply")
    step="update the Headscale connection"
    reply=$(
      {
        config cookie "headscale-ui.admin=$token"
        config data "$(jq -cn --rawfile key "$key" '{apikey:$key}')"
      } | request PATCH /api/backend/update-token-key --config - --header 'Content-Type: application/json'
    )
    expect '.status == 200 and .data.success == true'
    ;;
esac

step="record the applied connection"
printf '%s\n' "$fingerprint" >"$stamp.new"
mv "$stamp.new" "$stamp"

#!/usr/bin/env bash
set -euo pipefail

version_from_path() {
  local path=$1
  if [[ "$path" =~ ^/nix/store/[^/]+-rex-([^/]+)/bin/rex$ ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
  else
    printf 'unverified\n'
  fi
}

rex_row() {
  printf '%s\t%s\n' "$1" "$(version_from_path "$(readlink -f "$2" 2>/dev/null || true)")"
}

host_report() {
  local mode=$1 service pid cli process comm
  local -a manager=(systemctl) args
  if [[ "$mode" == home ]]; then
    export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
    manager+=(--user)
    service=rex.service
    cli="$HOME/.nix-profile/bin/rex"
    [[ -x "$cli" ]] || cli="$HOME/.local/state/nix/profiles/profile/bin/rex"
    rex_row cli "$cli"
  else
    service=rex-login-server.service
    rex_row cli /run/current-system/sw/bin/rex
    if [[ -x /etc/profiles/per-user/kradalby/bin/rex ]]; then
      rex_row user-cli /etc/profiles/per-user/kradalby/bin/rex
    fi
  fi
  pid=$("${manager[@]}" show "$service" --property=MainPID --value)
  if [[ "$pid" =~ ^[1-9][0-9]*$ ]] && "${manager[@]}" is-active --quiet "$service"; then
    rex_row "$service" "/proc/$pid/exe"
  else
    printf '%s\tunverified\n' "$service"
  fi

  for process in /proc/[0-9]*; do
    [[ -r "$process/comm" ]] || continue
    { read -r comm <"$process/comm"; } 2>/dev/null || continue
    [[ "$comm" == rex ]] || continue
    if [[ "$mode" == home && ! -O "$process" ]]; then
      continue
    fi
    if ! { mapfile -d '' -t args <"$process/cmdline"; } 2>/dev/null; then
      printf 'account-pid-%s\tunverified\n' "${process##*/}"
      continue
    fi
    if [[ "${args[1]:-} ${args[2]:-}" == 'server run' ]]; then
      rex_row "account-pid-${process##*/}" "$process/exe"
    fi
  done
}

check_report() {
  local host=$1 pin=$2 report=$3 component version failed=0
  [[ -n "$report" ]] || return 1
  while IFS=$'\t' read -r component version; do
    printf '%s\t%s\t%s\n' "$host" "$component" "$version"
    [[ "$version" == "$pin" ]] || failed=1
  done <<<"$report"
  return "$failed"
}

main() {
  local root pin upstream inventory host target mode report failed=0
  local -a hosts
  root=$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)
  cd "$root"
  pin=$(jq -er '.rex.url | capture("/(?<version>[0-9.]+-snapshot\\.[0-9]+)\\.tar\\.gz$").version' .tack/pins.lock.json)
  if ! upstream=$(curl -fsSL --max-time 25 https://pkgs.superlogical.com/rex/nix/snapshot.tar.gz |
    tar -xzO rex/sources.json | jq -er '.version'); then
    upstream=unverified
  fi
  printf 'upstream\t%s\nrepo-pin\t%s\n' "$upstream" "$pin"
  [[ "$upstream" == "$pin" ]] || failed=1

  if (($# == 0)); then
    inventory=$(nix eval --json .#nixosConfigurations --apply builtins.attrNames |
      jq -r '.[] | select(contains(".") | not)')
    mapfile -t hosts <<<"$inventory"
    set -- "${hosts[@]}" kradalby-llm
  fi
  for host in "$@"; do
    if [[ "$host" == kradalby-llm ]]; then
      target=ubuntu@$host
      mode=home
    else
      target=root@${host//./-}
      mode=system
    fi
    if report=$({
      declare -f version_from_path rex_row host_report
      printf 'set -euo pipefail\nhost_report %s\n' "$mode"
    } | ssh -o BatchMode=yes -o ConnectTimeout=5 -- "$target" bash -s); then
      check_report "$host" "$pin" "$report" || failed=1
    else
      printf '%s\tunverified\n' "$host"
      failed=1
    fi
  done
  return "$failed"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi

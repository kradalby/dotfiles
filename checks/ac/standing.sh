#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=/dev/null
source "$1"
root=$(mktemp -d)
export GIT_ROOT="$root/git" XDG_CONFIG_HOME="$root/config" XDG_CACHE_HOME="$root/cache"
export XDG_RUNTIME_DIR="$root/run" XDG_STATE_HOME="$root/state"
unset REX_SERVER REX_BLOCK REX_RUNTIME_DIR
SHELL=$(command -v bash)
export SHELL
mkdir -m 700 "$XDG_RUNTIME_DIR"
mkdir -p "$GIT_ROOT"/{app,infra}/.git "$XDG_CONFIG_HOME/ac"
cat >"$XDG_CONFIG_HOME/ac/standing.json" <<'JSON'
[{"repo":"app","role":"deploy","session":"app","tab":"deploy"},
 {"repo":"app","role":"triage","session":"app","tab":"triage"},
 {"repo":"infra","role":"","session":"app","tab":"infra"}]
JSON
socket="unix://$root/rex.sock"
# Point ac away from any real server file: the host's would reach live tabs.
export AC_SERVER_FILE="$root/ac-server"
# A missing server must stay missing even when ambient settings allow autostart.
if (
  export REX_AUTOSTART=true
  main standing >/dev/null 2>&1
); then
  echo 'ac started a Rex server outside systemd' >&2
  exit 1
fi
[[ ! -S "$XDG_RUNTIME_DIR/rex/server.sock" ]]
# An empty server file must fail closed, not fall back to discovery.
: >"$AC_SERVER_FILE"
if (main standing >/dev/null 2>&1); then
  echo 'empty server file reported success' >&2
  exit 1
fi
# From here ac reaches the test server through the real server-file branch.
echo "$socket" >"$AC_SERVER_FILE"
eval "ac_rex() $(declare -f rex | tail -n +2)"
rex() {
  if [[ "${fail_inspect:-}" == 1 && "$*" == "--autostart=false session inspect "* ]]; then
    return 1
  fi
  ac_rex "$@"
}
command rex server run --listen "$socket" --restore=false --state-dir "$root/state" >"$root/server.log" 2>&1 &
server=$!
trap 'kill "$server" 2>/dev/null || true; wait "$server" || true' EXIT
for _ in {1..100}; do
  rex ls >/dev/null 2>&1 && break
  sleep 0.05
done
rex ls >/dev/null || {
  cat "$root/server.log"
  exit 1
}

# Only the agent executable is a stand-in. Rex creates, tags and moves real tabs.
agent_argv() { printf '%s\0' sleep 300; }
rex new app --window zulu --shell=none -- sleep 300 >/dev/null
rex window new -s app deploy --focus=false --shell=none -- sleep 300 >/dev/null
rex window new -s app Beta --focus=false --shell=none -- sleep 300 >/dev/null
renamed=$(rex window new -s app renamed --focus=false --shell=none --json -- sleep 300)
rex block rename -s app "$(jq -r '.block_ids[0]' <<<"$renamed")" 'ac|app||triage|claude'
rex new other --window infra --shell=none -- sleep 300 >/dev/null
# A session keeps running without tabs, and inspect then has no windows key.
gone=$(rex new empty --window gone --shell=none --json -- sleep 300)
rex window close -s empty "$(jq -r '.initial_windows[0].window_id' <<<"$gone")" >/dev/null
rex session inspect empty --json | jq -e 'has("windows") | not' >/dev/null

# An interactive open, the web spawn and startup may race for the same fixed job.
(main spawn infra) &
spawn=$!
(main standing) &
standing=$!
(main infra)
wait "$spawn"
wait "$standing"
snapshot() { rex session inspect app --json | jq -c '[.windows[] | [.window_id,.label]]'; }
before=$(snapshot)
jq -e 'map(.[1]) == ["deploy","renamed","infra","Beta","zulu"]' <<<"$before" >/dev/null
rex window move -s app zulu --index 1 >/dev/null
(main permagent ensure app deploy)
(main standing)
[[ "$(snapshot)" == "$before" ]]
rex window ls -s other --json | jq -e '[.windows[].label] == ["infra"]' >/dev/null
# Bare ac sorts every session by visible label, including hand-made tabs.
rex window rename -s app zulu apple
rex window new -s other Alpha --focus=false --shell=none -- sleep 300 >/dev/null
(main) >/dev/null
expected=$(jq -c '.[0:3] + [[.[4][0], "apple"], .[3]]' <<<"$before")
[[ "$(snapshot)" == "$expected" ]]
rex window ls -s other --json | jq -e '[.windows[].label] == ["Alpha","infra"]' >/dev/null
(main ls) >/dev/null
[[ "$(snapshot)" == "$expected" ]]
before="$expected"
# Renaming an adopted window must not release its slot.
rex window rename -s app deploy release
(main standing)
[[ "$(snapshot)" == "$(jq -c '.[0][1] = "release"' <<<"$before")" ]]
# An incomplete inventory must never trigger a launch.
if (fail_inspect=1 main spawn infra); then
  echo 'failed inspection reported success' >&2
  exit 1
fi
# A restored tab can sit at a shell with someone's half-typed line, matched by
# name with no tag. ac must never type into it: Rex's own resume restarts agents.
rex window close -s app "$(jq -r '.[2][0]' <<<"$before")" >/dev/null
shell=$(rex window new -s app infra --focus=false --shell=none --json -- bash --norc --noprofile)
bid=$(jq -r '.block_ids[0]' <<<"$shell")
fg() { rex block call -s app -b "$bid" process | jq -r "$1"; }
for _ in {1..100}; do
  [[ "$(fg .child.name)" == bash ]] && break
  sleep 0.05
done
rex send -s app -b "$bid" "echo >$root/typed " >/dev/null
(main standing)
(main standing)
sleep 1
[[ ! -e "$root/typed" ]] || {
  echo 'ac submitted a half-typed line' >&2
  exit 1
}
shell=$(fg .child.pid)
[[ "$(fg .foreground.pid)" == "$shell" ]]
[[ -z "$(find "$XDG_STATE_HOME/ac" -name 'launch-*')" ]]
rex session inspect app --json | jq -e '[.windows[].label] | index("infra") == 2 and length == 5' >/dev/null
echo 'ok   standing tabs reuse IDs and keep order across opens, races and reruns'
echo 'ok   ac never types into an existing tab'

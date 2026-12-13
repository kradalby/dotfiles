#!/usr/bin/env bash
# Probe expressions are evaluated by the child Bash, not this test driver.
# shellcheck disable=SC2016
set -euo pipefail
hook=$1
loader=$2
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
export CODEX_HOME="$root/.codex"
unset CODEX_SESSION_ID BASH_ENV
mkdir -p "$root/bin" "$root/one/child" "$root/two" "$root/flake" "$CODEX_HOME"
touch "$root/one/.envrc" "$root/two/.envrc" "$root/flake/flake.nix"

# Keep the boundary independent of Nix/network access; exercise the installed
# loader with hostile shell literals, unsets, and two simultaneous sessions.
printf '#!%s\n' "$(command -v bash)" >"$root/bin/direnv"
cat >>"$root/bin/direnv" <<'MOCK'
set -eu
printf '%s\n' "$PWD" >> "$CODEX_HOME/loads"
[[ ! -f "$CODEX_HOME/fail" ]] || exit 1
cat "$CODEX_HOME/changes.json"
MOCK
printf '#!%s\n' "$(command -v bash)" >"$root/bin/nix"
cat >>"$root/bin/nix" <<'MOCK'
set -eu
[[ "$*" == 'print-dev-env --json' ]]
printf '%s\n' '{"variables":{"DEV_TOOL":{"type":"exported","value":"from-flake"},"LOCAL_ONLY":{"type":"var","value":"hidden"}}}'
MOCK
chmod +x "$root/bin/direnv" "$root/bin/nix"
export PATH="$root/bin:$PATH"

start() {
  jq -n --arg id "$1" --arg cwd "$2" '{hook_event_name:"SessionStart",session_id:$id,cwd:$cwd}' | bash "$hook"
}
probe() {
  CODEX_THREAD_ID="$1" BASH_ENV="$loader" bash -c "$2"
}

export EXPECTED="quote ' and a newline
\$(touch $root/injected)"
jq -n --arg value "$EXPECTED" '{DEV_TOOL:$value,REMOVE_ME:null,BASH_ENV:"bad",CODEX_THREAD_ID:"wrong",REX_BLOCK:"wrong"}' >"$CODEX_HOME/changes.json"
start one "$root/one/child"
export REMOVE_ME=old REX_BLOCK=original
probe one '[[ "$DEV_TOOL" == "$EXPECTED" && ! -v REMOVE_ME && "$CODEX_THREAD_ID" == one && "$REX_BLOCK" == original ]]'
probe one '[[ "$DEV_TOOL" == "$EXPECTED" ]]'
[[ ! -e "$root/injected" && $(wc -l <"$CODEX_HOME/loads") == 1 ]]
[[ $(stat -c %a "$CODEX_HOME/session-env") == 700 && $(stat -c %a "$CODEX_HOME/session-env/one.sh") == 600 ]]

printf '%s\n' '{"DEV_TOOL":"second"}' >"$CODEX_HOME/changes.json"
start two "$root/two"
probe two '[[ "$DEV_TOOL" == second ]]'
probe one '[[ "$DEV_TOOL" == "$EXPECTED" ]]'
CODEX_SESSION_ID=one probe descendant '[[ "$DEV_TOOL" == "$EXPECTED" && "$CODEX_THREAD_ID" == descendant ]]'

printf '%s\n' '{"DEV_TOOL":"refreshed"}' >"$CODEX_HOME/changes.json"
start one "$root/one"
probe one '[[ "$DEV_TOOL" == refreshed ]]'
probe two '[[ "$DEV_TOOL" == second ]]'
[[ $(wc -l <"$CODEX_HOME/loads") == 3 ]]
# No rewrite or evaluation on old tool payloads; invalid IDs cannot escape.
printf '%s\n' '{"hook_event_name":"PreToolUse","tool_name":"Bash"}' | bash "$hook"
if start ../escape "$root/one"; then exit 1; fi
[[ $(wc -l <"$CODEX_HOME/loads") == 3 ]]
# Loading errors invalidate stale snapshots instead of serving the old env.
touch "$CODEX_HOME/fail"
if start one "$root/one"; then exit 1; fi
[[ ! -e "$CODEX_HOME/session-env/one.sh" ]]
rm "$CODEX_HOME/fail"
start one "$root/flake"
probe one '[[ "$DEV_TOOL" == from-flake && ! -v LOCAL_ONLY ]]'
start one "$root"
probe one '[[ ! -v DEV_TOOL ]]'

# User config wins over system defaults. Retire only unchanged entries.
cd "$CODEX_HOME"
cat >config.toml <<'TOML'
# Keep this comment
[mcp_servers.playwright]
command = "/nix/store/old/bin/playwright-mcp"
args = ["--headless"]
[mcp_servers.retired]
url = "https://old.invalid"
[mcp_servers.edited]
url = "https://mine.invalid"
[mcp_servers.mine]
command = "custom"
[hooks.state.mine]
trusted_hash = "preserve"
TOML
chmod 600 config.toml
cat >codex.json <<'JSON'
{"playwright":{"command":"/nix/store/old/bin/playwright-mcp","args":["--headless"]},"retired":{"url":"https://old.invalid"},"edited":{"url":"https://old.invalid"}}
JSON
cat >reference.json <<'JSON'
{"hooks":{"SessionStart":[{"matcher":"startup","hooks":[{"command":"managed"}]}]}}
JSON
jq '.hooks.SessionStart += .hooks.SessionStart | .hooks.SessionStart[1].hooks += [{"command":"mine"},{"command":"managed","timeout":1}] | .other = true' reference.json >hooks.json
mkdir -p "$root/.config/opencode"
live="$root/.config/opencode/opencode.json"
echo '["playwright","retired","edited"]' >opencode.json
cat >"$live" <<'JSON'
{
  "model": "keep",
  "mcp": {"servers": {
    "playwright": {"type":"local","command":["/nix/store/old/bin/playwright-mcp","--headless"]},
    "retired": {"type":"remote","url":"https://old.invalid"},
    "edited": {"type":"remote","url":"https://mine.invalid"},
    "mine": {"type":"local","command":["custom"]}
  }}
}
JSON
echo '{"mcp":{"servers":{"playwright":{"type":"local","command":["new"]}}}}' >layer.json
python3 "$3" "$root" . layer.json reference.json
test ! -e codex.json
test ! -e opencode.json
jq -e '.model == "keep" and .mcp.servers == {
  edited:{type:"remote",url:"https://mine.invalid"},mine:{type:"local",command:["custom"]}
}' "$live"
test "$(stat -c %a config.toml)" = 600
grep -q 'Keep this comment' config.toml
python3 - <<'PY'
import tomllib
from pathlib import Path
config = tomllib.loads(Path("config.toml").read_text())
assert config["mcp_servers"] == {"edited": {"url": "https://mine.invalid"}, "mine": {"command": "custom"}}
assert config["hooks"]["state"]["mine"]["trusted_hash"] == "preserve"
PY
jq -e '.other and .hooks.SessionStart == [{"matcher":"startup","hooks":[{"command":"mine"},{"command":"managed","timeout":1}]}]' hooks.json
before=$(stat -c %i config.toml hooks.json "$live")
python3 "$3" "$root" . layer.json reference.json
test "$before" = "$(stat -c %i config.toml hooks.json "$live")"
# OpenCode-only hosts can verify entries against the current layer.
echo '["playwright"]' >opencode.json
cp layer.json "$live"
python3 "$3" "$root" . layer.json
jq -e '.mcp.servers == {}' "$live"
printf '%s\n' 'Session environment and agent upgrade checks passed'

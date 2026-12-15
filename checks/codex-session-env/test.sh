#!/usr/bin/env bash
# Probe expressions are evaluated by the child Bash, not this test driver.
# shellcheck disable=SC2016
set -euo pipefail
hook=$1
loader=$2
migrate=$3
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
model = "old"
approval_policy = "custom"
[features]
hooks = true
mine = true
[mcp_servers.playwright]
command = "/nix/store/old/bin/playwright-mcp"
args = ["--headless"]
[projects.mine]
trust_level = "trusted"
[mcp_servers.mac]
command = "/old/mac"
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
{"mac":{"command":"/old/mac","args":[]},"playwright":{"command":"/nix/store/old/bin/playwright-mcp","args":["--headless"]},"retired":{"url":"https://old.invalid"},"edited":{"url":"https://old.invalid"}}
JSON
mkdir -p previous/.codex previous/.config/opencode previous/.claude "$root/.claude"
cat >previous/.codex/config.toml.nix <<'TOML'
model = "old"
approval_policy = "on-request"
[features]
hooks = true
TOML
echo '{"permission":{"edit":"deny"},"model":"old"}' >previous/.config/opencode/opencode.json.nix
echo '{"effortLevel":"high","alwaysThinkingEnabled":true,"hooks":{"SessionStart":[{"hooks":[{"command":"old"}]}]}}' >previous/.claude/settings.json.nix
jq '.hooks.SessionStart[0].hooks += [{"command":"rex"}]' previous/.claude/settings.json.nix >"$root/.claude/settings.json"
cat >previous/.codex/hooks.json.nix <<'JSON'
{"hooks":{"SessionStart":[{"matcher":"startup","hooks":[{"command":"managed"}]}]}}
JSON
jq '.hooks.SessionStart += .hooks.SessionStart | .hooks.SessionStart[1].hooks += [{"command":"mine"},{"command":"managed","timeout":1}] | .other = true' previous/.codex/hooks.json.nix >hooks.json
mkdir -p "$root/.config/opencode"
live="$root/.config/opencode/opencode.json"
echo '["playwright","retired","edited"]' >opencode.json
cat >"$live" <<'JSON'
{
  "model": "keep",
  "permission": {"edit":"deny","mine":"allow"},
  "mcp": {"servers": {
    "playwright": {"type":"local","command":["/nix/store/old/bin/playwright-mcp","--headless"]},
    "retired": {"type":"remote","url":"https://old.invalid"},
    "edited": {"type":"remote","url":"https://mine.invalid"},
    "mine": {"type":"local","command":["custom"]}
  }}
}
JSON
cp opencode.json claude.json
cat >"$root/.claude.json" <<'JSON'
{
  "oauthAccount":{"accountUuid":"keep"},
  "mcpServers":{
    "playwright":{"type":"stdio","command":"/nix/store/old/bin/playwright-mcp","args":["--headless"]},
    "retired":{"type":"http","url":"https://old.invalid"},
    "edited":{"type":"http","url":"https://mine.invalid"},
    "mine":{"command":"custom"}
  }
}
JSON
echo '{"playwright":{"command":"new"}}' >servers.json
upgrade() {
  python3 "$migrate" "$root" . previous servers.json --codex --claude --opencode
}
upgrade
test ! -e claude.json
jq -e '.oauthAccount.accountUuid == "keep" and .mcpServers == {
  edited:{type:"http",url:"https://mine.invalid"},mine:{command:"custom"}
}' "$root/.claude.json"
jq -e '.effortLevel == "high" and .alwaysThinkingEnabled and .hooks.SessionStart[0].hooks == [{"command":"rex"}]' "$root/.claude/settings.json"
jq -e '.permission == {"mine":"allow"}' "$live"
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
assert "model" not in config and config["approval_policy"] == "custom"
assert config["features"] == {"mine": True}
assert config["projects"]["mine"]["trust_level"] == "trusted"
assert config["hooks"]["state"]["mine"]["trusted_hash"] == "preserve"
PY
jq -e '.other and .hooks.SessionStart == [{"matcher":"startup","hooks":[{"command":"mine"},{"command":"managed","timeout":1}]}]' hooks.json
before=$(stat -c %i config.toml hooks.json "$live")
upgrade
test "$before" = "$(stat -c %i config.toml hooks.json "$live")"
# OpenCode-only hosts can verify entries against the current layer.
echo '["playwright"]' >opencode.json
echo '{"mcp":{"servers":{"playwright":{"type":"local","command":["new"]}}}}' >"$live"
python3 "$migrate" "$root" . previous servers.json --opencode
jq -e '.mcp.servers == {}' "$live"
# A skipped generation and commented config must not block other migrations.
echo '{"hooks":{"PreToolUse":[]}}' >previous/.codex/hooks.json.nix
echo '["mac"]' >opencode.json
echo '{"mac":{"command":"/old/mac","args":[]}}' >codex.json
echo 'mcp_servers = {mac = { command = "/old/mac" }, mine = {command="keep"}}' >config.toml
printf '%s\n' '{ // comment' '}' >"$live"
upgrade 2>warning
grep -F "Skipping $live" warning
grep -F '// comment' "$live"
test -f opencode.json
test -f codex.json
python3 -c 'import tomllib; assert tomllib.load(open("config.toml","rb"))["mcp_servers"] == {"mine":{"command":"keep"}}'
echo '{"mcp":{"servers":{"mac":{"type":"local","command":["/old/mac"]}}}}' >"$live"
upgrade
jq -e '.mcp.servers == {}' "$live"
test ! -e opencode.json
test ! -e codex.json
mv "$root/.claude.json" "$root/removed.json"
echo '["mac"]' >claude.json
echo '{"effortLevel":"low","alwaysThinkingEnabled":false}' >"$root/.claude/settings.json"
upgrade
test ! -e claude.json
jq -e '.effortLevel == "low" and .alwaysThinkingEnabled == false' "$root/.claude/settings.json"
printf '%s\n' 'Session environment and agent upgrade checks passed'

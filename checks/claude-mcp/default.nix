{
  pkgs,
  self,
  ...
}:
let
  work = self.homeConfigurations."ubuntu@kradalby-llm".config;
  merge = pkgs.writeShellScript "merge-work-mcp" ''
    set -euo pipefail
    run() { "$@"; }
    ${work.home.activation.mcpServers.data}
  '';
  dropped = pkgs.writeShellScript "claude-dropped-plugins" ''
    set -euo pipefail
    run() { "$@"; }
    ${work.home.activation.claudeDroppedPlugins.data}
  '';
in
assert work.my.mcp.extraServers == { aperture.url = "http://ai.corp.ts.net/v1/mcp"; };
pkgs.runCommand "claude-mcp-test"
  {
    nativeBuildInputs = with pkgs; [
      bash
      coreutils
      gnused
      jq
    ];
  }
  ''
    unset BASH_ENV ENV
    # Work hosts never carry a personal-tailnet address.
    ! grep -qF dalby.ts.net ${merge}
    export HOME="$TMPDIR/home"
    mkdir -p "$HOME/.config/opencode"
    sed "s|${work.home.homeDirectory}|$HOME|g" ${merge} > "$TMPDIR/merge"
    echo '{"oauthAccount":{"accountUuid":"fixture"},"mcpServers":{"other":{"command":"custom"},"superlogical":{"url":"x"}}}' >"$HOME/.claude.json"
    echo '{"mcp":{"superlogical":{"type":"remote"},"aperture":{"type":"remote","url":"x"}}}' >"$HOME/.config/opencode/opencode.json"
    bash "$TMPDIR/merge"
    jq -e '.oauthAccount.accountUuid == "fixture" and .mcpServers == {other:{command:"custom"},aperture:{type:"http",url:"http://ai.corp.ts.net/v1/mcp"},superlogical:{type:"http",url:"https://www.superlogical.com/rex/community-mcp"}}' "$HOME/.claude.json"
    jq -e '.mcp == {servers:{aperture:{type:"remote",url:"http://ai.corp.ts.net/v1/mcp"},superlogical:{type:"remote",url:"https://www.superlogical.com/rex/community-mcp"}}}' "$HOME/.config/opencode/opencode.json"
    before=$(stat -c %i:%Y "$HOME/.claude.json")
    bash "$TMPDIR/merge"
    test "$before" = "$(stat -c %i:%Y "$HOME/.claude.json")"

    # Retired Claude plugins: only user-scoped installs are uninstalled.
    printf '#!/bin/sh\necho "$*" >>"$TMPDIR/claude.log"\n' >"$TMPDIR/claude-stub"
    chmod +x "$TMPDIR/claude-stub"
    sed -E "s|/nix/store/[^ ]*/bin/claude |$TMPDIR/claude-stub |" ${dropped} >"$TMPDIR/dropped"
    plugins="$HOME/.claude/plugins/installed_plugins.json"
    bash "$TMPDIR/dropped"
    mkdir -p "$(dirname "$plugins")"
    echo '{"plugins":{"github@claude-plugins-official":[{"scope":"project"}]}}' >"$plugins"
    bash "$TMPDIR/dropped"
    test ! -e "$TMPDIR/claude.log"
    echo '{"plugins":{"github@claude-plugins-official":[{"scope":"project"},{"scope":"user"}],"playwright@claude-plugins-official":[{"scope":"local"}]}}' >"$plugins"
    bash "$TMPDIR/dropped"
    test "$(cat "$TMPDIR/claude.log")" = "plugin uninstall --scope user github@claude-plugins-official"

    touch "$out"
  ''

{ pkgs, self }:
let
  lib = pkgs.lib;
  hub = import ../../metadata/mcp.nix;
  dev = self.nixosConfigurations."dev.ldn".config;
  home = dev.home-manager.users.kradalby;
  work = self.homeConfigurations."ubuntu@kradalby-llm".config;
  mac = self.darwinConfigurations.krair.config.home-manager.users.kradalby;
  layer = config: name: config.my.ai.layer.${name};
  dropped = pkgs.writeShellScript "claude-dropped-plugins" ''
    set -euo pipefail
    run() { "$@"; }
    ${work.home.activation.claudeDroppedPlugins.data}
  '';
in
# NixOS installs the whole layer through environment.etc.
assert lib.all (path: dev.environment.etc ? ${lib.removePrefix "/etc/" path}) (
  lib.attrNames home.my.ai.layer
);
assert
  lib.attrNames mac.my.ai.layer == [
    "/Library/Application Support/ClaudeCode/managed-settings.json"
    "/Library/Application Support/opencode/opencode.json"
    "/etc/codex/config.toml"
    "/etc/codex/hooks.json"
  ];
# A wrapper hides `claude` from Rex and leaks store paths into its resume command.
assert lib.all (c: c.programs.claude-code.finalPackage == c.programs.claude-code.package) [
  home
  work
  mac
];
pkgs.runCommand "ai-layer-test"
  {
    nativeBuildInputs = with pkgs; [
      bash
      gnused
      jq
      python3
    ];
  }
  ''
    claude=${layer home "/etc/claude-code/managed-settings.json"}
    jq -e '.managedMcpServers["hub-dev"] == {type:"http",url:"${hub.url}/mcp/dev"}
      and (.managedMcpServers | has("playwright") | not)
      and .permissions.defaultMode == "auto"
      and (.hooks.SessionStart | length) == 1' "$claude"
    # Ten pinned plugins and the MCP one.
    jq -e --arg mcp ${home.my.mcp.claudePlugin} \
      '.env.CLAUDE_CODE_PLUGIN_DIRS | split(":") | length == 11 and index($mcp) != null' "$claude"
    jq -e '.mcpServers | keys == ["playwright"] and .playwright.type == "stdio"' \
      ${home.my.mcp.claudePlugin}/.mcp.json
    jq -e '.name == "nix"' ${home.my.mcp.claudePlugin}/.claude-plugin/plugin.json

    python3 - ${layer home "/etc/codex/config.toml"} <<'PY'
    import sys, tomllib
    c = tomllib.load(open(sys.argv[1], "rb"))
    assert c["mcp_servers"]["hub-dev"] == {"url": "${hub.url}/mcp/dev"}
    assert c["mcp_servers"]["playwright"]["args"] == ["--headless"]
    assert c["features"]["hooks"] is True
    assert c["shell_environment_policy"]["set"]["BASH_ENV"] == "$HOME/.codex/hooks/session-env.sh"
    PY
    jq -e '.hooks.SessionStart[0].hooks[0].command == "\"$HOME/.codex/hooks/nix-dev-env.sh\""' \
      ${layer home "/etc/codex/hooks.json"}

    jq -e '.mcp.servers["hub-dev"] == {type:"remote",url:"${hub.url}/mcp/dev"}
      and .mcp.servers.playwright.type == "local" and (.provider | has("ollama"))' \
      ${layer home "/etc/opencode/opencode.json"}

    # Work hosts never carry a personal-tailnet address.
    ! grep -rqF dalby.ts.net ${lib.escapeShellArgs (lib.attrValues work.my.ai.layer)} \
      ${work.my.mcp.claudePlugin}/.mcp.json
    jq -e '.env.ANTHROPIC_BASE_URL == "http://ai.corp.ts.net" and .apiKeyHelper != null
      and (.env.PATH | startswith("${work.home.profileDirectory}/bin:"))
      and (.managedMcpServers | keys) == ["superlogical"]' \
      ${layer work "/etc/claude-code/managed-settings.json"}
    # Managed settings refuse plain http, so the proxy rides in the plugin.
    jq -e '.mcpServers.aperture == {type:"http",url:"http://ai.corp.ts.net/v1/mcp"}' \
      ${work.my.mcp.claudePlugin}/.mcp.json
    jq -e '(has("provider") | not) and (.model | startswith("aperture-")) and (.mcp.servers | has("aperture"))' \
      ${layer work "/etc/opencode/opencode.json"}
    grep -qF 'model_provider = "aperture"' ${layer work "/etc/codex/config.toml"}

    # The non-NixOS installer writes regular files at the declared paths.
    sed "s| /etc/| $TMPDIR/etc/|g" ${pkgs.writeText "install" work.my.ai.install} >"$TMPDIR/install"
    bash "$TMPDIR/install"
    cmp "$TMPDIR/etc/codex/config.toml" ${layer work "/etc/codex/config.toml"}
    test ! -L "$TMPDIR/etc/claude-code/managed-settings.json"

    # Retired Claude plugins: only user-scoped installs are uninstalled.
    export HOME="$TMPDIR/home"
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

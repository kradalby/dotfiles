{
  config,
  pkgs,
  lib,
  ...
}:
let
  ai = import ./ai.nix { inherit lib; };
  cfg = config.my.mcp;
  hub = import ../metadata/mcp.nix;
  jq = lib.getExe pkgs.jq;
  codex = lib.getExe pkgs.master.codex;
  home = config.home.homeDirectory;
  state = "${config.xdg.stateHome}/mcp";
  isDarwin = pkgs.stdenv.hostPlatform.isDarwin;
  claudePluginDirs = config.my.mutableJson.claude-settings.value.env.CLAUDE_CODE_PLUGIN_DIRS or null;

  # `{ url; }` or `{ command; args; }`.
  servers =
    lib.optionalAttrs cfg.hub (
      lib.mapAttrs' (g: _: lib.nameValuePair "hub-${g}" { url = "${hub.url}/mcp/${g}"; }) hub.groups
      // {
        # Drives a browser on this machine, so it stays local.
        playwright = {
          command = lib.getExe pkgs.playwright-mcp;
          args = lib.optional pkgs.stdenv.hostPlatform.isLinux "--headless";
        };
      }
    )
    # Hub hosts get Rex through hub-dev; it has its own OAuth.
    // lib.optionalAttrs (!cfg.hub) {
      superlogical.url = "https://www.superlogical.com/rex/community-mcp";
    }
    // cfg.extraServers;

  stdio = s: {
    inherit (s) command;
    args = s.args or [ ];
  };

  # JSON clients: file, server table, and the entry shape each one wants.
  clients = {
    claude = {
      file = ".claude.json";
      path = ".mcpServers";
      entry =
        s:
        if s ? url then
          {
            type = "http";
            inherit (s) url;
          }
        else
          { type = "stdio"; } // stdio s;
    };
    opencode = {
      file = ".config/opencode/opencode.json";
      path = ".mcp.servers";
      entry =
        s:
        if s ? url then
          {
            type = "remote";
            inherit (s) url;
          }
        else
          {
            type = "local";
            command = [ s.command ] ++ s.args or [ ];
          };
    };
  }
  // lib.optionalAttrs isDarwin {
    # Desktop only launches stdio servers; mcp-remote bridges to http ones,
    # OAuth included.
    claude-desktop = {
      file = "Library/Application Support/Claude/claude_desktop_config.json";
      path = ".mcpServers";
      entry =
        s:
        if s ? url then
          {
            command = lib.getExe pkgs.mcp-remote;
            args = [ s.url ];
          }
        else
          stdio s;
    };
  };

  # Names this module wrote before it kept state, removed on first run.
  # TODO: drop once every host has activated with state.
  legacy = builtins.toJSON [
    "picnic"
    "grafana"
    "superlogical"
    "nixos"
    "cook"
    "aperture"
  ];

  # Replaces the servers we wrote last time with the wanted ones; other
  # entries and keys stay. Only touches files the client already created.
  syncJson =
    name: c:
    let
      f = lib.escapeShellArg "${home}/${c.file}";
      s = lib.escapeShellArg "${state}/${name}.json";
      want = lib.escapeShellArg (builtins.toJSON (lib.mapAttrs (_: c.entry) servers));
    in
    ''
      if [ -f ${f} ]; then
        prev=$(cat ${s} 2>/dev/null || echo ${lib.escapeShellArg legacy})
        new=$(${jq} --argjson want ${want} --argjson prev "$prev" \
          '${c.path} = ((${c.path} // {}) | with_entries(select(.key as $k | $prev | index($k) | not))) + $want
           | if .mcp | type == "object" then .mcp |= with_entries(select(.key as $k | $prev | index($k) | not)) else . end' ${f})
        if [ "$new" != "$(${jq} . ${f})" ]; then
          printf '%s\n' "$new" >${f}.tmp && run mv ${f}.tmp ${f}
        fi
        printf '%s\n' ${lib.escapeShellArg (builtins.toJSON (builtins.attrNames servers))} >${s}
      fi
    '';

  # Codex owns its TOML, so its own CLI edits it; state holds what we added.
  syncCodex =
    let
      s = lib.escapeShellArg "${state}/codex.json";
      want = builtins.toJSON servers;
    in
    ''
      if [ -d ${lib.escapeShellArg "${home}/.codex"} ] && [ "$(cat ${s} 2>/dev/null)" != ${lib.escapeShellArg want} ]; then
        for n in $(${jq} -r 'if type == "object" then keys[] else .[] end' ${s} 2>/dev/null || ${jq} -rn ${lib.escapeShellArg legacy}'[]'); do
          run ${codex} mcp remove "$n" >/dev/null 2>&1 || true
        done
        ${lib.concatStrings (
          lib.mapAttrsToList (n: v: ''
            run ${codex} mcp add ${lib.escapeShellArg n} ${
              if v ? url then
                "--url ${lib.escapeShellArg v.url}"
              else
                "-- ${lib.escapeShellArgs ([ v.command ] ++ v.args or [ ])}"
            } >/dev/null
          '') servers
        )}
        printf '%s\n' ${lib.escapeShellArg want} >${s}
      fi
    '';

  # Sets one key in a client-owned JSON file.
  merge = file: path: value: ''
    f=${lib.escapeShellArg file}
    v=${lib.escapeShellArg (builtins.toJSON value)}
    if [ -z "''${DRY_RUN:-}" ] && [ -f "$f" ] && ! ${jq} -e --argjson v "$v" ${lib.escapeShellArg "${path} == $v"} "$f" >/dev/null; then
      tmp="$(mktemp "$f.XXXXXX")"
      if ${jq} -e --argjson v "$v" ${lib.escapeShellArg ''if type == "object" then ${path} = $v else error("expected a JSON object") end''} "$f" >"$tmp"; then
        run mv "$tmp" "$f"
      else
        rm -f "$tmp"
        exit 1
      fi
    fi
  '';
in
{
  options.my.mcp = {
    work = lib.mkEnableOption "work MCP scope, without personal-tailnet servers";
    # Only hosts granted svc:mcp in the tailnet ACL can reach the hub.
    hub = lib.mkEnableOption "the personal MCP hub";
    extraServers = lib.mkOption {
      type = lib.types.attrsOf lib.types.attrs;
      default = { };
      description = "Host-specific MCP servers (`{ url; }` or `{ command; args; }`) for every client.";
    };
  };

  # Hub-only groups (KVMs, github-write) are served but never registered, so
  # a session opts in: `claude --mcp-config "$(mcp-hub kvm-core-ldn)"`.
  config.home.packages = lib.optional cfg.hub (
    pkgs.writeShellApplication {
      name = "mcp-hub";
      runtimeInputs = [ pkgs.jq ];
      text = ''
        [ $# -gt 0 ] || { echo "usage: mcp-hub GROUP..." >&2; exit 2; }
        jq -n --arg url ${lib.escapeShellArg "${hub.url}/mcp/"} \
          '{mcpServers: ($ARGS.positional | map({key: "hub-\(.)", value: {type: "http", url: ($url + .)}}) | from_entries)}' \
          --args "$@"
      '';
    }
  );

  config.assertions = [
    {
      assertion = !(cfg.hub && cfg.work);
      message = "work hosts must not use the personal MCP hub";
    }
  ];

  # Mutable settings retain their seed; migrate only the previous declared PATH.
  config.home.activation.claudePath = lib.mkIf pkgs.stdenv.hostPlatform.isLinux (
    lib.hm.dag.entryAfter [ "mutableJson" ] ''
      settings=${lib.escapeShellArg "${home}/.claude/settings.json"}
      previous=${lib.escapeShellArg (lib.removePrefix "/run/wrappers/bin:" ai.claude.env.PATH)}
      if [ -f "$settings" ] && ${jq} -e --arg previous "$previous" '.env.PATH == $previous' "$settings" >/dev/null; then
        ${merge "${home}/.claude/settings.json" ".env.PATH" ai.claude.env.PATH}
      fi
    ''
  );

  # Settings are seeded once, so enforce the pinned plugin dirs on each switch.
  # Not programs.claude-code.plugins: Claude Code drops plugin paths that
  # escape the plugin dir, and skills-dir plugins lose to same-name marketplace ones.
  config.home.activation.claudePluginDirs = lib.mkIf (claudePluginDirs != null) (
    lib.hm.dag.entryAfter [ "writeBoundary" "mutableJson" ] (
      merge "${home}/.claude/settings.json" ".env.CLAUDE_CODE_PLUGIN_DIRS" claudePluginDirs
    )
  );

  # Settings are seeded once, so enforce the declared launch model on each switch.
  config.home.activation.claudeModel = lib.hm.dag.entryAfter [ "mutableJson" ] (
    merge "${home}/.claude/settings.json" ".env.ANTHROPIC_MODEL" ai.claude.env.ANTHROPIC_MODEL
  );

  # Clients rewrite these files, so they cannot be home.file symlinks.
  config.home.activation.mcpServers = lib.hm.dag.entryAfter [ "writeBoundary" "mutableJson" ] (
    "mkdir -p ${lib.escapeShellArg state}\n"
    + lib.concatStrings (lib.mapAttrsToList syncJson clients)
    + syncCodex
  );
}

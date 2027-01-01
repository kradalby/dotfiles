{
  config,
  pkgs,
  lib,
  ...
}:
let
  cfg = config.my.mcp;
  hub = import ../metadata/mcp.nix;
  jq = lib.getExe pkgs.jq;
  home = config.home.homeDirectory;
  state = "${config.xdg.stateHome}/mcp";
  json = pkgs.formats.json { };

  # `{ url; }` or `{ command; args; }`.
  servers =
    lib.optionalAttrs cfg.hub (
      lib.genAttrs' cfg.hubGroups (g: lib.nameValuePair "hub-${g}" { url = "${hub.url}/mcp/${g}"; })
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

  claudeEntry =
    s:
    if s ? url then
      {
        type = "http";
        inherit (s) url;
      }
    else
      { type = "stdio"; } // stdio s;

  # Claude's managed settings take https servers only. The rest ride in a
  # plugin, which names their tools mcp__plugin_nix_<server>__*.
  managed = lib.filterAttrs (_: s: lib.hasPrefix "https://" (s.url or "")) servers;
  # Copies, not links: Claude Code drops paths that resolve outside the plugin.
  claudePlugin = pkgs.runCommand "claude-nix-mcp-plugin" { } ''
    mkdir -p $out/.claude-plugin
    cp ${
      json.generate "plugin.json" {
        name = "nix";
        description = "MCP servers from Nix that managed settings cannot carry.";
      }
    } $out/.claude-plugin/plugin.json
    cp ${
      json.generate "mcp.json" {
        mcpServers = lib.mapAttrs (_: claudeEntry) (removeAttrs servers (lib.attrNames managed));
      }
    } $out/.mcp.json
  '';

  # Desktop only launches stdio servers; mcp-remote bridges to http ones,
  # OAuth included.
  desktopFile = "${home}/Library/Application Support/Claude/claude_desktop_config.json";
  desktopEntry =
    s:
    if s ? url then
      {
        command = lib.getExe pkgs.mcp-remote;
        args = [ s.url ];
      }
    else
      stdio s;
in
{
  options.my.mcp = {
    work = lib.mkEnableOption "work MCP scope, without personal-tailnet servers";
    # Only hosts with grants on tag:mcp-gate in the tailnet policy can use the hub.
    hub = lib.mkEnableOption "the personal MCP hub";
    hubGroups = lib.mkOption {
      type = lib.types.listOf (lib.types.enum (lib.attrNames hub.groups));
      default = lib.attrNames hub.groups;
      description = "Hub groups to register: the ones the tailnet policy grants this host.";
    };
    extraServers = lib.mkOption {
      type = lib.types.attrsOf lib.types.attrs;
      default = { };
      description = "Host-specific MCP servers (`{ url; }` or `{ command; args; }`) for every client.";
    };
    servers = lib.mkOption {
      type = lib.types.attrsOf lib.types.attrs;
      readOnly = true;
      description = "Client-independent MCP definitions for matching legacy registrations.";
    };
    claudePlugin = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      description = "Claude plugin with the servers that managed settings refuse.";
    };
  };

  config = {
    assertions = [
      {
        assertion = !(cfg.hub && cfg.work);
        message = "work hosts must not use the personal MCP hub";
      }
    ];
    # Hub-only groups (KVMs, github-write) are served but never registered, so
    # a session opts in: `claude --mcp-config "$(mcp-hub kvm-core-ldn)"`.
    home.packages = lib.optional cfg.hub (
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

    my.mcp = { inherit servers claudePlugin; };

    my.ai = {
      claude.managedMcpServers = lib.mapAttrs (_: claudeEntry) managed;
      codex.mcp_servers = lib.mkIf config.my.packages.ai.codex (
        lib.mapAttrs (_: s: if s ? url then { inherit (s) url; } else stdio s) servers
      );
      opencode.mcp.servers = lib.mapAttrs (
        _: s:
        if s ? url then
          {
            type = "remote";
            inherit (s) url;
          }
        else
          {
            type = "local";
            command = [ s.command ] ++ s.args or [ ];
          }
      ) servers;
    };

    # Claude Desktop has no system layer and rewrites its own file, so swap
    # only the servers written last time; other entries and keys stay.
    home.activation.mcpServers = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin (
      lib.hm.dag.entryAfter [ "writeBoundary" ] (
        let
          f = lib.escapeShellArg desktopFile;
          s = lib.escapeShellArg "${state}/claude-desktop.json";
          want = lib.escapeShellArg (builtins.toJSON (lib.mapAttrs (_: desktopEntry) servers));
        in
        ''
          if [ -f ${f} ]; then
            mkdir -p ${lib.escapeShellArg state}
            prev=$(cat ${s} 2>/dev/null || echo '[]')
            new=$(${jq} --argjson want ${want} --argjson prev "$prev" \
              '.mcpServers = ((.mcpServers // {}) | with_entries(select(.key as $k | $prev | index($k) | not))) + $want' ${f})
            if [ "$new" != "$(${jq} . ${f})" ]; then
              printf '%s\n' "$new" >${f}.tmp && run mv ${f}.tmp ${f}
            fi
            printf '%s\n' ${lib.escapeShellArg (builtins.toJSON (builtins.attrNames servers))} >${s}
          fi
        ''
      )
    );
  };
}

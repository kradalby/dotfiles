{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.ai;
  claude = config.programs.claude-code.enable;
  inherit (config.my.packages.ai) codex opencode;
  goCache =
    if pkgs.stdenv.hostPlatform.isDarwin then
      "${config.home.homeDirectory}/Library/Caches/go-build"
    else
      "${config.xdg.cacheHome}/go-build";
  ai = import ./ai.nix { inherit pkgs goCache; };
  json = pkgs.formats.json { };
  toml = pkgs.formats.toml { };
  python = pkgs.python3.withPackages (p: [ p.tomlkit ]);
  # macOS keeps Claude's and OpenCode's system config outside /etc.
  system = if pkgs.stdenv.hostPlatform.isDarwin then "/Library/Application Support" else "/etc";
  claudeDir = if pkgs.stdenv.hostPlatform.isDarwin then "ClaudeCode" else "claude-code";
  settings =
    description:
    lib.mkOption {
      inherit (json) type;
      default = { };
      inherit description;
    };
in
{
  options.my.ai = {
    claude = settings "Claude Code managed settings.";
    codex = settings "Codex system config.toml.";
    codexHooks = settings "Codex system hooks.json.";
    opencode = settings "OpenCode system opencode.json.";

    layer = lib.mkOption {
      type = lib.types.attrsOf lib.types.path;
      readOnly = true;
      description = ''
        Claude managed policy overrides user settings. Effort and thinking
        stay in the writable user file. OpenCode loads system settings last,
        so declared keys win over global and project values. Codex user and
        project settings override system defaults. Hooks from both Codex
        layers run. The host installs these files outside $HOME.
      '';
    };

    install = lib.mkOption {
      type = lib.types.lines;
      readOnly = true;
      description = "Root shell commands that install `layer`, for hosts without environment.etc.";
    };
  };

  # Sandboxes need the writable root to exist before the first Go build.
  config.home.activation.agentGoCache = lib.mkIf (claude || codex || opencode) (
    lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      run mkdir -p ${lib.escapeShellArg goCache}
    ''
  );

  # TODO: Drop once every host has switched from the mutable seeds.
  config.home.activation.aiLayerMigration =
    let
      servers = json.generate "mcp-servers.json" config.my.mcp.servers;
      files =
        lib.optional claude "$mcpState/claude.json"
        ++ lib.optionals codex [
          "$previous/.codex/config.toml.nix"
          "$previous/.codex/hooks.json.nix"
          "$mcpState/codex.json"
        ]
        ++ lib.optionals opencode [
          "$previous/.config/opencode/opencode.json.nix"
          "$mcpState/opencode.json"
        ];
      clients =
        lib.optional claude "--claude"
        ++ lib.optional codex "--codex"
        ++ lib.optional opencode "--opencode";
    in
    lib.hm.dag.entryBetween [ "linkGeneration" "codexPlugins" "rexClaudeHook" ] [ "writeBoundary" ] ''
      previous="''${oldGenPath:-}/home-files"
      mcpState=${lib.escapeShellArg "${config.xdg.stateHome}/mcp"}
      for file in ${lib.concatMapStringsSep " " (file: ''"${file}"'') files}; do
        [[ -f "$file" ]] || continue
        run ${python}/bin/python3 ${../pkgs/scripts/ai-layer-migrate.py} \
          "$HOME" "$mcpState" "$previous" ${servers} ${lib.escapeShellArgs clients}
        break
      done
    '';

  config.my.ai = {
    # Standalone sessions inherit PATH from their launcher (including Rex).
    claude = ai.claude // {
      env =
        if config.submoduleSupport.enable then ai.claude.env else removeAttrs ai.claude.env [ "PATH" ];
    };
    codex = lib.mkIf codex ai.codex;
    codexHooks = lib.mkIf codex ai.codexHooks;
    # The default Splash endpoint lives on the personal tailnet.
    opencode = if config.my.mcp.work then removeAttrs ai.opencode [ "providers" ] else ai.opencode;

    layer =
      lib.optionalAttrs claude {
        "${system}/${claudeDir}/managed-settings.json" =
          json.generate "claude-managed-settings.json" cfg.claude;
      }
      // lib.optionalAttrs opencode {
        "${system}/opencode/opencode.json" = json.generate "opencode.json" cfg.opencode;
      }
      // lib.optionalAttrs codex {
        "/etc/codex/config.toml" = toml.generate "codex-config.toml" cfg.codex;
        "/etc/codex/hooks.json" = json.generate "codex-hooks.json" cfg.codexHooks;
      };

    # shortcut: a file dropped from `layer` stays on disk; remove it by hand.
    install = ''
      (
        set -e
        # Check the whole set before replacing anything. Keep the last copy
        # beside each file so an administrator's later edits are detectable.
        # An array: shellcheck rejects a loop over one literal path.
        files=( ${lib.escapeShellArgs (lib.attrNames cfg.layer)} )
        for file in "''${files[@]}"; do
          saved="$file.dotfiles"
          parent=$(dirname "$file")
          if [[ ! -L "$parent" && ( ! -e "$parent" || -d "$parent" ) && ! -L "$file" && ! -L "$saved" ]]; then
            if [[ ! -e "$file" && ! -e "$saved" ]]; then continue; fi
            if [[ -f "$file" && -f "$saved" ]] && cmp -s "$file" "$saved"; then continue; fi
          fi
          echo "Refusing to overwrite unmanaged or changed settings at $file" >&2
          exit 1
        done
        ${lib.concatStrings (
          lib.mapAttrsToList (path: source: ''
            mkdir -p ${lib.escapeShellArg (dirOf path)}
            install -m444 ${source} ${lib.escapeShellArg path}
            install -m444 ${source} ${lib.escapeShellArg (path + ".dotfiles")}
          '') cfg.layer
        )}
      )
    '';
  };
}

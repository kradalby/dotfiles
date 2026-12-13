{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.ai;
  ai = import ./ai.nix { inherit lib; };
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
        System config files, by absolute path. Each agent reads its file on
        every start. Codex user settings override system defaults and hooks
        from both layers run. The host installs these outside $HOME with
        environment.etc on NixOS and `install` elsewhere.
      '';
    };

    install = lib.mkOption {
      type = lib.types.lines;
      readOnly = true;
      description = "Root shell commands that install `layer`, for hosts without environment.etc.";
    };
  };

  # The previous generation's reference identifies our hook even after unlinking.
  config.home.activation.aiLayerMigration =
    let
      codex = config.my.packages.ai.codex;
      layer = cfg.layer."${system}/opencode/opencode.json";
    in
    lib.hm.dag.entryBetween (lib.optional codex "codexPlugins") [ "writeBoundary" ] ''
      previousHooks="''${oldGenPath:-}/home-files/.codex/hooks.json.nix"
      mcpState=${lib.escapeShellArg "${config.xdg.stateHome}/mcp"}
      if [[ -f "$mcpState/opencode.json" ${lib.optionalString codex ''|| -f "$previousHooks" || -f "$mcpState/codex.json"''} ]]; then
        run ${python}/bin/python3 ${../pkgs/scripts/ai-layer-migrate.py} \
          "$HOME" "$mcpState" ${layer} ${lib.optionalString codex ''"$previousHooks"''}
      fi
    '';

  config.my.ai = {
    inherit (ai) claude;
    codex = lib.mkIf config.my.packages.ai.codex ai.codex;
    codexHooks = lib.mkIf config.my.packages.ai.codex ai.codexHooks;
    # The default Splash endpoint lives on the personal tailnet.
    opencode = if config.my.mcp.work then removeAttrs ai.opencode [ "providers" ] else ai.opencode;

    layer = {
      "${system}/${claudeDir}/managed-settings.json" =
        json.generate "claude-managed-settings.json" cfg.claude;
      "${system}/opencode/opencode.json" = json.generate "opencode.json" cfg.opencode;
    }
    // lib.optionalAttrs config.my.packages.ai.codex {
      "/etc/codex/config.toml" = toml.generate "codex-config.toml" cfg.codex;
      "/etc/codex/hooks.json" = json.generate "codex-hooks.json" cfg.codexHooks;
    };

    # shortcut: a file dropped from `layer` stays on disk; remove it by hand.
    install = ''
      (
        set -e
        ${lib.concatStrings (
          lib.mapAttrsToList (path: source: ''
            mkdir -p ${lib.escapeShellArg (dirOf path)}
            install -m444 ${source} ${lib.escapeShellArg path}
          '') cfg.layer
        )}
      )
    '';
  };
}

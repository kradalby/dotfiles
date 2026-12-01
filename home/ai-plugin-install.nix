{
  config,
  lib,
  pkgs,
  ...
}:
let
  plugins = pkgs.ai-plugins;
  codexInstall = import ../pkgs/scripts/codex-plugin-install.nix { inherit pkgs; };
in
{
  home.activation.codexPlugins = lib.mkIf (config.my.mutableJson ? codex) (
    lib.hm.dag.entryAfter [ "writeBoundary" "mutableJson" "codexSessionEnvironment" ] (
      lib.concatStrings (
        lib.mapAttrsToList (_: source: ''
          run ${codexInstall}/bin/codex-plugin-install ${source.root}
        '') plugins.codex
      )
    )
  );

  # Claude keeps a marketplace install of a plugin alive after its
  # --plugin-dir copy is gone. Only user-scoped installs are ours to remove.
  # TODO: drop once every host has activated this.
  home.activation.claudeDroppedPlugins = lib.mkIf config.my.packages.ai.enable (
    lib.hm.dag.entryAfter [ "writeBoundary" ] (
      lib.concatMapStrings
        (id: ''
          if ${lib.getExe pkgs.jq} -e --arg id ${id} 'any(.plugins[$id][]?; .scope == "user")' "$HOME/.claude/plugins/installed_plugins.json" >/dev/null 2>&1; then
            run ${lib.getExe pkgs.master.claude-code} plugin uninstall --scope user ${id}
          fi
        '')
        [
          "github@claude-plugins-official"
          "playwright@claude-plugins-official"
        ]
    )
  );

  xdg.configFile = lib.mkIf (config.my.packages.ai.enable && config.my.packages.ai.opencode) (
    lib.mapAttrs' (
      name: source: lib.nameValuePair "opencode/plugins/${name}.js" { inherit source; }
    ) plugins.opencode
    // lib.mapAttrs' (
      name: source: lib.nameValuePair "opencode/skills/${name}" { inherit source; }
    ) plugins.opencodeSkills
    //
      lib.genAttrs
        (map (name: "opencode/agents/${name}.md") [
          "cavecrew-investigator"
          "cavecrew-builder"
          "cavecrew-reviewer"
        ])
        (name: {
          source = "${plugins.opencodeAgents}/${builtins.baseNameOf name}";
        })
  );
}

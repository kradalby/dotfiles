# Cooklang skills for agents. The cook MCP server is served by the hub
# (metadata/mcp.nix). Set only on hosts that hold a synced recipe folder.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  recipes = config.my.cooklang.recipes;
  skillsDir = "${pkgs.cook-mcp.src}/skills";
  skills = builtins.attrNames (
    lib.filterAttrs (_: type: type == "directory") (builtins.readDir skillsDir)
  );
in
{
  options.my.cooklang.recipes = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = null;
    description = "Synced Cooklang recipe folder; enables the Cooklang skills.";
  };

  config = lib.mkIf (recipes != null) {
    # Whole directories: Codex skips a symlinked SKILL.md. Force lets a link
    # replace the folder an earlier generation left there.
    home.file = lib.mkMerge (
      map (
        n:
        lib.genAttrs [ ".claude/skills/${n}" ".agents/skills/${n}" ] (_: {
          source = "${skillsDir}/${n}";
          force = true;
        })
      ) skills
    );
  };
}

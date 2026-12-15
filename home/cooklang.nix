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
  codex = config.my.packages.ai.codex;
in
{
  options.my.cooklang.recipes = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = null;
    description = "Synced Cooklang recipe folder; enables the Cooklang skills.";
  };

  config = lib.mkIf (recipes != null) {
    home.file = lib.mkMerge (
      map (
        n:
        {
          ".claude/skills/${n}/SKILL.md".source = "${skillsDir}/${n}/SKILL.md";
          ".agents/skills/${n}/SKILL.md".source = "${skillsDir}/${n}/SKILL.md";
        }
        # Codex follows directory links, but skips a symlinked SKILL.md.
        // lib.optionalAttrs codex { ".codex/skills/${n}".source = "${skillsDir}/${n}"; }
      ) skills
    );
  };
}

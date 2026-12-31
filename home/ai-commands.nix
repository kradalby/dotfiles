{
  config,
  lib,
  pkgs,
  ...
}:
let
  commandDirectory = ../rc/claude/commands;
  pbtExplorer = ../rc/skills/pbt-explorer;

  commandSkills = import ./command-skills.nix { inherit lib pkgs; };
  skills = commandSkills // {
    rex = pkgs.rex-skill;
  };
  codexSkills =
    if config.my.packages.ai.codex then
      skills // { pbt-explorer = pbtExplorer; }
    else
      { rex = pkgs.rex-skill; };
in
{
  # Keep leaf links for rollback. Home Manager cannot replace a directory
  # with a link when the incoming tree still contains the same SKILL.md.
  home.file =
    lib.mapAttrs' (
      name: source:
      lib.nameValuePair ".agents/skills/${name}/SKILL.md" {
        source = "${source}/SKILL.md";
        force = name == "rex";
      }
    ) skills
    # Codex skips linked SKILL.md files but follows directory links.
    // lib.mapAttrs' (
      name: source:
      lib.nameValuePair ".codex/skills/${name}" {
        inherit source;
        force = name == "rex";
      }
    ) codexSkills
    // {
      ".agents/skills/pbt-explorer".source = pbtExplorer;
      ".claude/skills/pbt-explorer".source = pbtExplorer;
      ".claude/commands" = {
        source = commandDirectory;
        recursive = true;
      };
      # Not gated on my.packages.ai: some hosts run these agents with those options off.
      ".claude/skills/rex/SKILL.md" = {
        source = "${pkgs.rex-skill}/SKILL.md";
        force = true;
      };
    };

  # The skill only tells an agent to run this command.
  home.packages = [ pkgs.rex-cli ];

  xdg.configFile."opencode/commands".source = pkgs.symlinkJoin {
    name = "opencode-commands";
    paths = [
      commandDirectory
    ]
    ++ lib.optional (
      config.my.packages.ai.enable && config.my.packages.ai.opencode
    ) pkgs.ai-plugins.opencodeCommands;
  };
}

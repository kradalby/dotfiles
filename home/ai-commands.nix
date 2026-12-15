{
  config,
  lib,
  pkgs,
  ...
}:
let
  commandDirectory = ../rc/claude/commands;
  pbtExplorer = ../rc/skills/pbt-explorer;

  # Claude and OpenCode consume these files directly. The other agents use the
  # Agent Skills standard, so wrap the same source without duplicating prompts.
  commandSkills =
    lib.mapAttrs'
      (
        fileName: _:
        let
          skillName = lib.removeSuffix ".md" fileName;
          lines = lib.splitString "\n" (builtins.readFile (commandDirectory + "/${fileName}"));
          takeUntil =
            predicate: remaining:
            if remaining == [ ] || predicate (builtins.head remaining) then
              [ ]
            else
              [ (builtins.head remaining) ] ++ takeUntil predicate (builtins.tail remaining);
          dropThrough =
            predicate: remaining:
            if remaining == [ ] then
              [ ]
            else if predicate (builtins.head remaining) then
              builtins.tail remaining
            else
              dropThrough predicate (builtins.tail remaining);
          frontmatter = takeUntil (line: line == "---") (builtins.tail lines);
          field =
            name:
            let
              prefix = "${name}: ";
              line = lib.findFirst (lib.hasPrefix prefix) null frontmatter;
            in
            if line == null then null else lib.removePrefix prefix line;
          description = field "description";
          argumentHint = field "argument-hint";
          body = lib.concatStringsSep "\n" (dropThrough (line: line == "---") (builtins.tail lines));
        in
        lib.nameValuePair skillName (
          pkgs.writeTextDir "SKILL.md" (
            if description == null then
              throw "${fileName} must define a description in its frontmatter"
            else
              ''
                ---
                name: ${skillName}
                description: ${builtins.toJSON description}
                ---

                # ${skillName}

                This skill is generated from `rc/claude/commands/${fileName}`.
                Treat text supplied after the skill name as `$ARGUMENTS` wherever
                that placeholder appears below. Execute shell interpolation directives
                (`!` followed by a backtick-delimited command) at invocation time and
                use their output at that location.
                ${lib.optionalString (argumentHint != null) "Expected arguments: ${argumentHint}"}

                ${body}
              ''
          )
        )
      )
      (
        lib.filterAttrs (name: type: type == "regular" && lib.hasSuffix ".md" name) (
          builtins.readDir commandDirectory
        )
      );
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

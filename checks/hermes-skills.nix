# Asks the pinned Hermes which skills it puts in the prompt of a new session.
{ pkgs, self }:
let
  inherit (pkgs) lib;
  inherit (self.nixosConfigurations.hermes) config;
  hermes = config.home-manager.users.hermes.services.hermes-agent.package;
  expected =
    map (lib.removeSuffix ".md") (lib.attrNames (builtins.readDir ../rc/claude/commands))
    ++ lib.attrNames (builtins.readDir ../rc/skills);
  prompt = pkgs.writeText "prompt.py" ''
    from agent.prompt_builder import build_skills_system_prompt

    print(build_skills_system_prompt())
  '';
in
pkgs.runCommand "hermes-skills-check" { } ''
  export HOME=$TMPDIR HERMES_HOME=$TMPDIR/.hermes
  mkdir -p "$HERMES_HOME"
  cp ${config.environment.etc."hermes/config.yaml".source} "$HERMES_HOME/config.yaml"
  python=$(sed -n "s/^export HERMES_PYTHON='\(.*\)'$/\1/p" ${hermes}/bin/hermes)
  "$python" ${prompt} > prompt.txt
  for skill in ${lib.escapeShellArgs expected}; do
    grep -qE "^ +- $skill: " prompt.txt || { cat prompt.txt; echo "missing: $skill"; exit 1; }
  done
  touch $out
''

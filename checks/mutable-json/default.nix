{
  pkgs,
  self,
  inputs,
}:
let
  lib = pkgs.lib;
  dag = import (inputs.home-manager + "/modules/lib/dag.nix") { inherit lib; };
  configs = [
    self.homeConfigurations."ubuntu@kradalby-llm".config
    self.darwinConfigurations.krair.config.home-manager.users.kradalby
    self.darwinConfigurations.kratail2.config.home-manager.users.kradalby
  ];
  ordered =
    config:
    let
      names = map (entry: entry.name) (dag.topoSort config.home.activation).result;
      index =
        name:
        lib.lists.findFirstIndex (entry: entry == name) (throw "missing activation node ${name}") names;
    in
    index "aiLayerMigration" < index "linkGeneration" && index "linkGeneration" < index "mutableJson";
  base = {
    home.username = "fixture";
    home.homeDirectory = "/fixture";
    home.stateVersion = "26.05";
  };
  skills = [
    ".agents/skills/kreview"
    ".agents/skills/rex"
    ".agents/skills/cooklang"
    ".claude/skills/cooklang-editing"
  ];
  dev = self.nixosConfigurations."dev.ldn".config.home-manager.users.kradalby;
  skillFiles = lib.filterAttrs (
    path: _: lib.any (dir: path == dir || path == "${dir}/SKILL.md") skills
  ) dev.home.file;
  old = inputs.home-manager.lib.homeManagerConfiguration {
    inherit pkgs;
    modules = [
      base
      {
        home.file = lib.genAttrs (map (dir: "${dir}/SKILL.md") skills) (_: {
          text = "previous";
        });
      }
      { home.file.".config/tool/config.json".text = ''{"old":true}''; }
    ];
  };
  new = inputs.home-manager.lib.homeManagerConfiguration {
    inherit pkgs;
    modules = [
      ../../home/mutable-json.nix
      base
      {
        home.file = lib.mapAttrs (_: file: { inherit (file) source force; }) skillFiles;
        my.mutableJson.codex = {
          target = ".codex/config.toml";
          format = "toml";
          value.model = "seeded-model";
        };
        my.mutableJson.fixture = {
          target = ".config/tool/config.json";
          value.canonical = true;
        };
      }
    ];
  };
  seed = pkgs.writeShellScript "seed-mutable-json" ''
    set -euo pipefail
    run() { "$@"; }
    ${new.config.home.activation.mutableJson.data}
  '';
  link =
    generation:
    pkgs.writeShellScript "link-mutable-json" ''
      set -euo pipefail
      export VERBOSE_ARG=""
      ${generation.config.lib.bash.initHomeManagerLib}
      ${generation.config.home.activation.checkLinkTargets.data}
      ${generation.config.home.activation.linkGeneration.data}
    '';
in
assert lib.all ordered configs;
pkgs.runCommand "mutable-json-test"
  {
    nativeBuildInputs = with pkgs; [
      bash
      coreutils
      findutils
      gettext
    ];
  }
  ''
    unset BASH_ENV ENV
    export HOME="$TMPDIR/fresh"
    mkdir -p "$HOME"
    ${seed}
    test -f "$HOME/.config/tool/config.json"
    test ! -L "$HOME/.config/tool/config.json"
    test -w "$HOME/.config/tool/config.json"
    test "$(stat -c %a "$HOME/.config/tool/config.json")" = 644
    grep -F 'model = "seeded-model"' "$HOME/.codex/config.toml"

    export HOME="$TMPDIR/migration"
    export oldGenPath="$TMPDIR/old"
    export newGenPath="$TMPDIR/new"
    mkdir -p "$HOME/.config/tool" "$oldGenPath" "$newGenPath"
    ln -s ${old.config.home-files} "$oldGenPath/home-files"
    ln -s ${new.config.home-files} "$newGenPath/home-files"
    env -u oldGenPath newGenPath="$oldGenPath" ${link old}
    test -L "$HOME/.agents/skills/kreview/SKILL.md"
    ${link new}
    test ! -e "$HOME/.config/tool/config.json"
    ${seed}
    cmp "$HOME/.config/tool/config.json" "$HOME/.config/tool/config.json.nix"
    test ! -L "$HOME/.config/tool/config.json"
    test -w "$HOME/.config/tool/config.json"

    printf '%s\n' '{"deliberate":true}' > "$HOME/.config/tool/config.json"
    chmod 600 "$HOME/.config/tool/config.json"
    printf '%s\n' 'model = "user-model"' > "$HOME/.codex/config.toml"
    codexBefore="$(sha256sum "$HOME/.codex/config.toml") $(stat -c %i:%a:%Y "$HOME/.codex/config.toml")"
    before="$(sha256sum "$HOME/.config/tool/config.json") $(stat -c %i:%a:%Y "$HOME/.config/tool/config.json")"
    ${link new}
    ${seed}
    ${seed}
    test "$before" = "$(sha256sum "$HOME/.config/tool/config.json") $(stat -c %i:%a:%Y "$HOME/.config/tool/config.json")"
    test "$codexBefore" = "$(sha256sum "$HOME/.codex/config.toml") $(stat -c %i:%a:%Y "$HOME/.codex/config.toml")"
    for dir in ${lib.escapeShellArgs skills}; do
      test ! -L "$HOME/$dir"
      test -L "$HOME/$dir/SKILL.md"
      test "$(cat "$HOME/$dir/SKILL.md")" != previous
    done
    # Rollback invokes the previous generation's collision check too.
    export HOME="$TMPDIR/skills"
    mkdir -p "$HOME"
    env -u oldGenPath newGenPath="$oldGenPath" ${link old}
    ${link new}
    env oldGenPath="$newGenPath" newGenPath="$oldGenPath" ${link old}
    for dir in ${lib.escapeShellArgs skills}; do
      test "$(cat "$HOME/$dir/SKILL.md")" = previous
    done
    touch "$out"
  ''

{ pkgs }:
let
  goCache = "/home/test/.cache/go-build";
  ai = import ../../home/ai.nix { inherit pkgs goCache; };
  profile = ai.codex.permissions.${ai.codex.default_permissions};
in
assert profile.extends == ":workspace";
assert profile.filesystem == { "${goCache}" = "write"; };
assert builtins.elem goCache ai.claude.permissions.additionalDirectories;
assert ai.opencode.permission.external_directory."${goCache}/**" == "allow";
pkgs.runCommand "claude-path-test"
  {
    nativeBuildInputs = with pkgs; [
      bash
      coreutils
    ];
  }
  ''
    mkdir -p "$TMPDIR/wrappers" "$TMPDIR/system"
    cat > "$TMPDIR/wrappers/sudo" <<'SH'
    #!${pkgs.bash}/bin/bash
    printf '%s\n' wrapper-selected
    SH
    chmod +x "$TMPDIR/wrappers/sudo"
    ln -s ${pkgs.sudo}/bin/sudo "$TMPDIR/system/sudo"
    declared=${pkgs.lib.escapeShellArg ai.claude.env.PATH}
    mapped="''${declared//\/run\/wrappers\/bin/$TMPDIR/wrappers}"
    mapped="''${mapped//\/run\/current-system\/sw\/bin/$TMPDIR/system}"
    selected=$(env -i PATH="$mapped" ${pkgs.bash}/bin/bash --noprofile --norc -c 'command -v sudo')
    test "$selected" = "$TMPDIR/wrappers/sudo"
    test "$(env -i PATH="$mapped" ${pkgs.bash}/bin/bash --noprofile --norc -c 'sudo -n -l')" = wrapper-selected

    if env -i PATH="$TMPDIR/system" ${pkgs.bash}/bin/bash --noprofile --norc -c 'sudo -n -l' >"$TMPDIR/control.log" 2>&1; then
      echo 'the non-setuid sudo control unexpectedly succeeded' >&2
      exit 1
    fi
    test ! -u ${pkgs.sudo}/bin/sudo
    touch "$out"
  ''

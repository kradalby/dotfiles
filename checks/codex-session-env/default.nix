{ pkgs }:
pkgs.runCommand "codex-session-env-test"
  {
    nativeBuildInputs = with pkgs; [
      bash
      coreutils
      jq
    ];
  }
  ''
    bash ${./test.sh} \
      ${../../pkgs/scripts/codex-nix-dev-env-hook.sh} \
      ${../../pkgs/scripts/codex-session-env.sh}
    touch "$out"
  ''

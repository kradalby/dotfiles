{ pkgs, ... }:
pkgs.writeShellApplication {
  name = "gh-await-issue";
  runtimeInputs = with pkgs; [
    coreutils
    gh
  ];
  text = builtins.readFile ./gh-await-issue.sh;
}

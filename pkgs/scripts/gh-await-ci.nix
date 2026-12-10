{ pkgs, ... }:
pkgs.writeShellApplication {
  name = "gh-await-ci";
  runtimeInputs = with pkgs; [
    coreutils
    gawk
    gh
    gnugrep
    gnused
  ];
  text = builtins.readFile ./gh-await-ci.sh;
}

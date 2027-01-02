# The build user of a remote nix builder. Who may use it: garnix-build-target.nix
# (CI) and rnb-build-target.nix (krair).
{ pkgs, ... }:
{
  users.groups.nix-ssh = { };
  users.users.nix-ssh = {
    isSystemUser = true;
    group = "nix-ssh";
    shell = "${pkgs.bashInteractive}/bin/bash"; # forced command runs via $SHELL -c; nologin breaks it
  };
  # Pin each key to the nix-daemon protocol only. nix-ssh is still a trusted nix
  # user (a remote builder must be), so this caps SSH surface, not the reach.
  nix.settings.trusted-users = [ "nix-ssh" ];
}

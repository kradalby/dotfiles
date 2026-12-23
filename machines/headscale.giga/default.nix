# VM on core.giga (IncusOS) running several headscale servers in containers;
# see README.md and ../core.giga/README.md.
{ pkgs, ... }:
let
  sshKeys = import ../../metadata/ssh.nix;
in
{
  imports = [
    ../../common/base.nix
    ../../common/incus-vm-giga.nix
    ../../common/systemd-exporter.nix
    ../../common/tailscale.nix
    ../../modules/headscales.nix
    ./storage.nix
    ./sfiber.nix
    ./kradalby.nix
    ./hsnet.nix
    ./litestream.nix
    ./restic.nix
  ];

  networking.hostName = "headscale";

  # ARC cap for this guest's RAM (common/incus-zfs.nix).
  boot.kernelParams = [ "zfs.zfs_arc_max=536870912" ];

  # The join key grants only tag:server: the infra repo's device tags must list
  # the same set.
  services.tailscale.tags = [
    # tag:server: the grants that let tag:monitoring scrape this host.
    "tag:server"
    # backup-client: the restic rest-servers accept only this tag (restic.nix).
    "tag:backup-client"
  ];

  # For reading databases by hand.
  environment.systemPackages = [ pkgs.sqlite ];

  users.users.root.openssh.authorizedKeys.keys = sshKeys.main ++ sshKeys.kradalby ++ sshKeys.work;
  users.users.kradalby.openssh.authorizedKeys.keys = sshKeys.main ++ sshKeys.kradalby ++ sshKeys.work;

  system.stateVersion = "26.11";
}

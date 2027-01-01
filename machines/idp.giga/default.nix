# VM on core.giga (IncusOS) for tsidp, which signs the OIDC logins of the
# tailnet; see ./README.md.
{ lib, ... }:
let
  sshKeys = import ../../metadata/ssh.nix;
in
{
  imports = [
    ../../common/base.nix
    ../../common/incus-vm-giga.nix
    ../../common/systemd-exporter.nix
    ../../common/tailscale.nix
    ./tsidp.nix
  ];

  networking.hostName = "idp";

  # ARC cap for this guest's RAM (common/incus-zfs.nix).
  boot.kernelParams = [ "zfs.zfs_arc_max=268435456" ];

  # Own join key and tags: never tag:server, which dev.ldn may enter as root.
  age.secrets.tailscale-preauthkey.file = lib.mkForce ../../secrets/idp-giga-tskey.age;
  services.tailscale.tags = [
    "tag:vault"
    "tag:bk-idp-giga"
  ];

  # Root here can log in as anyone: no login surface but ssh, and no mail.
  services.rex.loginServer.enable = false;
  services.nullmailer.enable = lib.mkForce false;
  services.lldpd.enable = lib.mkForce false;

  users.users.root.openssh.authorizedKeys.keys = sshKeys.kradalby;

  system.stateVersion = "26.11";
}

{ config, lib, ... }:
let
  sshKeys = import ../../metadata/ssh.nix;
in
{
  imports = [
    ../../common/base.nix
    ../../common/incus-vm-ldn.nix
    ../../common/systemd-exporter.nix
    ../../common/tailscale.nix
    ../../common/ts1p.nix
  ];

  networking = {
    hostName = "ts1p";
    hostId = "5e7ec0de";
    interfaces."${config.my.lan}" = {
      useDHCP = false;
      ipv4.addresses = [
        {
          address = "10.65.0.30";
          prefixLength = 24;
        }
      ];
      ipv4.routes = [
        {
          address = "10.65.0.1";
          prefixLength = 32;
        }
      ];
    };
  };

  # Management is tailnet-only: dev.ldn and its agents share this LAN. The way in
  # without the tailnet is `incus exec core-ldn:ts1p`.
  services.openssh.openFirewall = lib.mkForce false;
  networking.firewall.allowedUDPPortRanges = lib.mkForce [ ];

  # Not tag:server, which dev.ldn may enter as root (../ts1p.giga/README.md).
  services.tailscale.tags = lib.mkForce [ "tag:vault" ];

  users.users.root.openssh.authorizedKeys.keys = sshKeys.main ++ sshKeys.kradalby;

  age.secrets.ts1p-op-token.file = ../../secrets/ts1p-op-token.age;
  services.ts1p = {
    hostname = "setec-ldn";
    service = "setec";
    environmentFile = config.age.secrets.ts1p-op-token.path;
  };
  # The file's path never changes, so a new token would not restart it.
  systemd.services.ts1p.restartTriggers = [ config.age.secrets.ts1p-op-token.file ];
}

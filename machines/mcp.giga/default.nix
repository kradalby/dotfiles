# VM on core.giga (IncusOS) for MCPHub and mcp-gate; see ./README.md.
{ lib, ... }:
let
  sshKeys = import ../../metadata/ssh.nix;
in
{
  imports = [
    ../../common/base.nix
    ../../common/incus-vm-giga.nix
    ../../common/postgres.nix
    ../../common/systemd-exporter.nix
    ../../common/tailscale.nix
    ./mail-mcp.nix
    ./mcp-gate.nix
    ./mcphub.nix
    ./metrics.nix
    ./picnic-mcp.nix
  ];

  networking.hostName = "mcp";

  # ARC cap for this guest's RAM (common/incus-zfs.nix).
  boot.kernelParams = [ "zfs.zfs_arc_max=536870912" ];

  # Own join key and tags: never tag:server, which dev.ldn may enter as root.
  age.secrets.tailscale-preauthkey.file = lib.mkForce ../../secrets/mcp-giga-tskey.age;
  services.tailscale.tags = [
    "tag:vault"
    "tag:mcphub"
  ];

  # Runs community code: no login surface, and no way to send mail as the fleet.
  services.rex.loginServer.enable = false;
  services.nullmailer.enable = lib.mkForce false;
  services.lldpd.enable = lib.mkForce false;

  # The hub is the only client.
  services.postgresql.enableTCPIP = lib.mkForce false;
  services.prometheus.exporters.postgres.enable = lib.mkForce false;
  # Incus snapshots the whole VM; losing it costs logins, not data.
  services.postgresqlBackup.enable = lib.mkForce false;

  users.users.root.openssh.authorizedKeys.keys = sshKeys.main ++ sshKeys.kradalby ++ sshKeys.work;
  users.users.kradalby.openssh.authorizedKeys.keys = sshKeys.main ++ sshKeys.kradalby ++ sshKeys.work;

  system.stateVersion = "26.11";
}

# VM on core.giga (IncusOS) for public web apps behind gw.giga's proxy; see
# ./README.md.
{ lib, ... }:
let
  sshKeys = import ../../metadata/ssh.nix;

  # Ports the apps on this host serve to gw's proxy.
  appPorts = [
    56661 # krapage
    56664 # hvor
    56670 # leidenquiz
    56671 # files
    63464 # asparges
  ];
in
{
  imports = [
    ../../common/base.nix
    ../../common/incus-vm-giga.nix
    ../../common/systemd-exporter.nix
    ../../common/tailscale.nix
    ./asparges.nix
    ./files.nix
    ./hvor.nix
    ./krapage.nix
    ./leidenquiz.nix
    ./state.nix
  ];

  networking.hostName = "web";

  # ARC cap for this guest's RAM (common/incus-zfs.nix).
  boot.kernelParams = [ "zfs.zfs_arc_max=1073741824" ];

  services.tailscale.tags = [
    "tag:server" # the monitoring grant
    "tag:backup-client" # the restic servers and the pushgateway (state.nix)
  ];

  # Apps are reached only through gw, which proxies from its internal address.
  networking.nftables.enable = true;
  networking.firewall.extraInputRules = lib.mkIf (appPorts != [ ]) ''
    ip saddr 10.60.10.1 tcp dport { ${lib.concatMapStringsSep ", " toString appPorts} } accept
  '';

  users.users.root.openssh.authorizedKeys.keys = sshKeys.main ++ sshKeys.kradalby ++ sshKeys.work;
  users.users.kradalby.openssh.authorizedKeys.keys = sshKeys.main ++ sshKeys.kradalby ++ sshKeys.work;

  system.stateVersion = "26.11";
}

# VM on core.giga (IncusOS) running several headscale servers in containers;
# see README.md and ../core.giga/README.md.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  sshKeys = import ../../metadata/ssh.nix;
in
{
  imports = [
    ../../common/base.nix
    ../../common/incus.nix
    ../../common/systemd-exporter.nix
    ../../common/tailscale.nix
    ../../modules/headscales.nix
    ./sfiber.nix
    ./kradalby.nix
    ./hsnet.nix
    ./litestream.nix
    ./restic.nix
  ];

  networking = {
    hostName = "headscale";
    domain = "giga.fap.no";
    # The host hands out fixed DHCPv4/DHCPv6 leases.
    interfaces.${config.my.lan}.useDHCP = true;
    # The NIC's IPv6 filter admits only the leased address.
    tempAddresses = "disabled";
  };

  # The host matches the fixed v6 lease on the MAC, which only a link-layer
  # DUID carries.
  systemd.network.config.dhcpV6Config.DUIDType = "link-layer";

  # Management is tailnet-only: nothing opens on the segment.
  services.openssh.openFirewall = lib.mkForce false;
  networking.firewall.allowedUDPPortRanges = lib.mkForce [ ];

  services.tailscale.tags = [
    # tag:server: the grants that let tag:monitoring scrape this host.
    "tag:server"
    # backup-client: the restic rest-servers accept only this tag (restic.nix).
    "tag:backup-client"
  ];

  # The restore and migration steps in README.md check databases with it.
  environment.systemPackages = [ pkgs.sqlite ];

  users.users.root.openssh.authorizedKeys.keys = sshKeys.main ++ sshKeys.kradalby ++ sshKeys.work;
  users.users.kradalby.openssh.authorizedKeys.keys = sshKeys.main ++ sshKeys.kradalby ++ sshKeys.work;

  system.stateVersion = "26.11";
}

# VM on core.giga (IncusOS) for public web apps behind gw.giga's proxy; see
# ./README.md.
{ config, lib, ... }:
let
  sshKeys = import ../../metadata/ssh.nix;

  # Ports the apps on this host serve to gw's proxy.
  appPorts = [ ];
in
{
  imports = [
    ../../common/base.nix
    ../../common/incus.nix
    ../../common/systemd-exporter.nix
    ../../common/tailscale.nix
  ];

  networking = {
    hostName = "web";
    domain = "giga.fap.no";
    # The host hands out fixed DHCPv4/DHCPv6 leases.
    interfaces.${config.my.lan}.useDHCP = true;
    # The NIC's IPv6 filter admits only the leased address.
    tempAddresses = "disabled";
  };

  # The host matches the fixed v6 lease on the MAC, which only a link-layer
  # DUID carries.
  systemd.network.config.dhcpV6Config.DUIDType = "link-layer";

  # tag:server carries the monitoring grant.
  services.tailscale.tags = [ "tag:server" ];

  # Management is tailnet-only: nothing opens on the segment.
  services.openssh.openFirewall = lib.mkForce false;
  networking.firewall.allowedUDPPortRanges = lib.mkForce [ ];

  # Apps are reached only through gw, which proxies from its internal address.
  networking.nftables.enable = true;
  networking.firewall.extraInputRules = lib.mkIf (appPorts != [ ]) ''
    ip saddr 10.60.10.1 tcp dport { ${lib.concatMapStringsSep ", " toString appPorts} } accept
  '';

  users.users.root.openssh.authorizedKeys.keys = sshKeys.main ++ sshKeys.kradalby ++ sshKeys.work;
  users.users.kradalby.openssh.authorizedKeys.keys = sshKeys.main ++ sshKeys.kradalby ++ sshKeys.work;

  system.stateVersion = "26.11";
}

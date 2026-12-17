# Second dev box beside dev.ldn, on core.giga (IncusOS). Same role, none of
# dev.ldn's site duties: the standing agents, subnet routes and LAN-only
# bits stay there.
{ config, lib, ... }:
{
  imports = [
    ../../profiles/dev
    ../../common/incus.nix
  ];

  networking = {
    hostName = "dev";
    domain = "giga.fap.no";
    # The host hands out fixed DHCPv4/DHCPv6 leases.
    interfaces.${config.my.lan}.useDHCP = true;
    # The NIC's IPv6 filter admits only the leased address.
    tempAddresses = "disabled";
  };

  # The host matches the fixed v6 lease on the MAC, which only a link-layer
  # DUID carries.
  systemd.network.config.dhcpV6Config.DUIDType = "link-layer";

  services.tailscale.tags = [ "tag:server" ];

  # Management is tailnet-only: nothing opens on the segment.
  services.openssh.openFirewall = lib.mkForce false;
  networking.firewall.allowedUDPPortRanges = lib.mkForce [ ];

  # Off until a headscale.kradalby.no key is minted for this host
  # (secrets/headscale-kradalby-dev-giga-preauthkey.age).
  services.tailscales.headscale.enable = lib.mkForce false;

  # The disk is on a pool with no redundancy, so restic is the only copy of
  # anything not pushed. Offsite repo name on Jotta: opaque, nothing
  # host-identifying on the provider side.
  services.restic.jobs.jotta.targetHost = "d285c069cc970daa5bea235e39bbfddb";

  system.stateVersion = "26.11";
}

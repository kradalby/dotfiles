# A guest on a core.giga segment behind gw.giga: the host hands it fixed
# DHCPv4/DHCPv6 leases, and gw is its v4 router. The host file sets
# hostName, tags, stateVersion, its ARC cap and any port it serves on the
# segment. Root is ZFS (./incus-zfs.nix), so the guest must be created from
# that image.
{ config, lib, ... }:
let
  hostname = builtins.replaceStrings [ ".fap.no" "." ] [ "" "-" ] config.networking.fqdn;
in
{
  imports = [ ./incus-zfs.nix ];

  networking = {
    domain = "giga.fap.no";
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

  # Egress is gw's shared v4, so an exit node or app connector here would
  # hand the tailnet the front door's address. mkForce, not an append:
  # tailscale set rejects a repeated flag. Drops advertiseRoutes too.
  services.tailscale = {
    useRoutingFeatures = lib.mkForce "client";
    extraSetFlags = lib.mkForce [
      "--ssh=true"
      "--accept-dns=true"
      "--accept-routes=true"
      "--advertise-exit-node=false"
      "--advertise-connector=false"
      "--advertise-routes="
      "--webclient=true"
      "--hostname=${hostname}"
    ];
  };
}

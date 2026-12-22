# IPv4 edge for the giga segments: WAN, NAT44 and segment isolation,
# all derived from network.json. That file is rendered from the same Terraform
# data that creates the bridges and pins the NIC MACs; edit it there, not here.
#
# Not an IPv6 router: the host owns each segment's /64 and sends the RAs and
# DNS. In staging the gateway uses DHCPv6 on internal. In production the
# host routes a dedicated /64 via wan6. The gateway never forwards v6.
{ config, lib, ... }:
let
  net = builtins.fromJSON (builtins.readFile ./network.json);
  inherit (net) segments;

  wan = "wan0";
  publicV6 = (net.wan6 or null) != null;
  lanOf = name: "lan-${name}";
  lans = map lanOf (lib.attrNames segments);
  lanSet = "{ ${lib.concatMapStringsSep ", " (l: ''"${l}"'') lans} }";
  # Only staging needs IPv6 on a LAN interface.
  v6Segment = "internal";
  # Rendered, not written here: it changes during the cutover.
  publicV4 = lib.head (lib.splitString "/" net.wan.address4);
in
{
  my.wan = wan;
  my.lan = lib.mkForce (lanOf v6Segment);

  # Names keyed on the MACs Terraform pins, never on PCI probe order.
  systemd.network.links =
    lib.mapAttrs'
      (
        name: mac:
        lib.nameValuePair "10-${name}" {
          matchConfig = {
            Type = "ether";
            MACAddress = mac;
          };
          linkConfig.Name = name;
        }
      )
      (
        {
          ${wan} = net.wan.mac;
        }
        // lib.optionalAttrs publicV6 { wan6 = net.wan6.mac; }
        // lib.mapAttrs' (n: s: lib.nameValuePair (lanOf n) s.mac) segments
      );

  systemd.network.networks = {
    "20-${wan}" = lib.mkMerge [
      {
        matchConfig.Name = wan;
        # The provider sends the routed /48 to IncusOS, not via RA.
        networkConfig.IPv6AcceptRA = false;
        linkConfig.RequiredForOnline = "routable";
      }
      (
        if net.wan.dhcp then
          {
            networkConfig.DHCP = "ipv4";
            # resolved keeps the fleet DoT resolvers.
            dhcpV4Config.UseDNS = false;
          }
        else
          {
            address = [ net.wan.address4 ];
            routes = [ { Gateway = net.wan.gateway4; } ];
          }
      )
    ];
    "20-wan6" = lib.mkIf publicV6 {
      matchConfig.Name = "wan6";
      address = [ net.wan6.address6 ];
      routes = [ { Gateway = net.wan6.gateway6; } ];
      networkConfig.IPv6AcceptRA = false;
      linkConfig.RequiredForOnline = "routable";
    };
  }
  // lib.mapAttrs' (
    name: s:
    let
      v6 = !publicV6 && name == v6Segment;
    in
    lib.nameValuePair "20-${lanOf name}" {
      matchConfig.Name = lanOf name;
      address = [ s.address4 ];
      # No DHCP server: the host hands every guest its fixed lease, with this
      # address as the router.
      networkConfig = {
        IPv6AcceptRA = v6;
        LinkLocalAddressing = if v6 then "ipv6" else "no";
      };
      # The host's RDNSS would hand resolved plain-53 servers under forced DoT.
      ipv6AcceptRAConfig = lib.mkIf v6 { UseDNS = false; };
      # The host matches its fixed v6 lease on the MAC, which only a
      # link-layer DUID carries.
      dhcpV6Config = lib.mkIf v6 { DUIDType = "link-layer"; };
      linkConfig.RequiredForOnline = "no";
    }
  ) segments;

  # Only "client": "both"/"server" would turn on v6 forwarding.
  services.tailscale.useRoutingFeatures = lib.mkForce "client";
  boot.kernel.sysctl."net.ipv6.conf.all.forwarding" = lib.mkForce 0;

  networking.nftables.enable = true;

  networking.nat = {
    enable = true;
    enableIPv6 = false;
    externalInterface = wan;
    internalInterfaces = lans;
  };

  networking.firewall = {
    # The global lists are mkForce'd so module defaults (openssh, mosh, nginx)
    # cannot open the WAN or the segments. Management is tailnet-only.
    allowedTCPPorts = lib.mkForce [ ];
    allowedUDPPorts = lib.mkForce [ ];
    allowedUDPPortRanges = lib.mkForce [ ];
    trustedInterfaces = [ "tailscale0" ];

    interfaces = lib.genAttrs ([ wan ] ++ lib.optional publicV6 "wan6") (_: {
      allowedUDPPorts = [
        config.services.tailscale.port
        config.services.tailscale.relayServerPort
      ];
    });

    # The public proxy (proxy.nix) answers on the public addresses only, never
    # on gw's private segment legs. The public v4 is reachable from the WAN and
    # from every segment, as from anywhere on the internet. Public v6 arrives
    # on wan6. In staging it arrives on the v6 segment instead, where gw's
    # only global address is the published one.
    extraInputRules = ''
      ip daddr ${publicV4} tcp dport { 80, 443 } accept comment "public proxy"
      ${
        if publicV6 then
          ''iifname "wan6" ip6 daddr ${lib.head (lib.splitString "/" net.wan6.address6)}''
        else
          ''iifname "${lanOf v6Segment}" ip6 daddr != fe80::/10''
      } tcp dport { 80, 443 } accept comment "public proxy"
    '';

    filterForward = true;
    # mkBefore: networking.nat accepts segment -> WAN for both families, and
    # these drops must come first. v6 forwarding is also off in the kernel.
    # Guests get the internet, not whatever private network sits behind the
    # WAN (in staging that is the host's own management port).
    # Nothing accepts segment -> segment, so that is dropped both ways.
    # A guest that sends mail from gw's address would spend the reputation of
    # every name behind it. gw's own mail is output, not forward.
    extraForwardRules = lib.mkBefore ''
      meta nfproto ipv6 drop comment "not an IPv6 router"
      iifname ${lanSet} ip daddr { 10.0.0.0/8, 100.64.0.0/10, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16 } drop comment "no private destinations"
      iifname ${lanSet} tcp dport 25 drop comment "no guest mail from the shared address"
    '';
  };
}

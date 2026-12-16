# IPv4 edge for the giga segments: WAN, NAT44, DHCPv4 and segment isolation,
# all derived from network.json. That file is rendered from the same Terraform
# data that creates the bridges and pins the NIC MACs; edit it there, not here.
#
# Not an IPv6 router: the host owns each segment's /64 and sends the RAs and
# DNS. The gateway takes an address from the internal segment like any guest,
# and never forwards v6.
{ config, lib, ... }:
let
  net = builtins.fromJSON (builtins.readFile ./network.json);
  inherit (net) segments;

  wan = "wan0";
  lanOf = name: "lan-${name}";
  lans = map lanOf (lib.attrNames segments);
  # The segment the gateway takes its own IPv6 from.
  v6Segment = "internal";
in
{
  my.wan = wan;
  my.lan = lib.mkForce (lanOf v6Segment);

  # Names keyed on the MACs Terraform pins, never on PCI probe order.
  systemd.network.links = lib.mapAttrs' (
    name: mac:
    lib.nameValuePair "10-${name}" {
      matchConfig = {
        Type = "ether";
        MACAddress = mac;
      };
      linkConfig.Name = name;
    }
  ) ({ ${wan} = net.wan.mac; } // lib.mapAttrs' (n: s: lib.nameValuePair (lanOf n) s.mac) segments);

  systemd.network.networks = {
    "20-${wan}" = lib.mkMerge [
      {
        matchConfig.Name = wan;
        # v6 comes from the internal segment; keep the provider LAN v4-only.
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
  }
  // lib.mapAttrs' (
    name: s:
    let
      v6 = name == v6Segment;
    in
    lib.nameValuePair "20-${lanOf name}" {
      matchConfig.Name = lanOf name;
      address = [ s.address4 ];
      networkConfig = {
        DHCPServer = true;
        IPv6AcceptRA = v6;
        LinkLocalAddressing = if v6 then "ipv6" else "no";
      };
      # The host's RDNSS would hand resolved plain-53 servers under forced DoT.
      ipv6AcceptRAConfig = lib.mkIf v6 { UseDNS = false; };
      dhcpServerConfig = {
        PoolOffset = s.dhcp4_pool.offset;
        PoolSize = s.dhcp4_pool.size;
        EmitRouter = true;
        # Public resolvers for v4-only guests; the gateway serves no DNS
        # itself, and v6 guests also get resolvers from the host's RAs.
        EmitDNS = true;
        DNS = [
          "9.9.9.9"
          "1.1.1.1"
        ];
        EmitNTP = false;
      };
      dhcpServerStaticLeases = map (r: {
        MACAddress = r.mac;
        Address = r.address4;
      }) s.reservations;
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
    # The global lists are mkForce'd so module defaults (openssh, mosh) cannot
    # open the WAN or the segments. Management is tailnet-only.
    allowedTCPPorts = lib.mkForce [ ];
    allowedUDPPorts = lib.mkForce [ ];
    allowedUDPPortRanges = lib.mkForce [ ];
    trustedInterfaces = [ "tailscale0" ];

    interfaces = {
      ${wan}.allowedUDPPorts = [
        config.services.tailscale.port
        config.services.tailscale.relayServerPort
      ];
    }
    // lib.genAttrs lans (_: {
      allowedUDPPorts = [ 67 ];
    });

    filterForward = true;
    # mkBefore: networking.nat accepts segment -> WAN for both families, and
    # these drops must come first. v6 forwarding is also off in the kernel.
    # Guests get the internet, not whatever private network sits behind the
    # WAN (in staging that is the host's own management port).
    # Nothing accepts segment -> segment, so that is dropped both ways.
    extraForwardRules = lib.mkBefore ''
      meta nfproto ipv6 drop comment "not an IPv6 router"
      iifname { ${
        lib.concatMapStringsSep ", " (l: ''"${l}"'') lans
      } } ip daddr { 10.0.0.0/8, 100.64.0.0/10, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16 } drop comment "no private destinations"
    '';
  };
}

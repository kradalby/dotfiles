# gw.giga with its own network and mail modules. `net` plays core.giga, the
# provider LAN and the internet; `web` and `agent` are guests on two segments;
# `peer` is a tailnet client that uses gw as its exit node, over a NIC named
# tailscale0. tailscaled does not run: `tailscaled-rules` mirrors what it
# installs, its own filter is not covered.
{ pkgs, inputs }:
let
  inherit (pkgs) lib;
  net = lib.importJSON ../machines/gw.giga/network.json;
  addr = cidr: lib.head (lib.splitString "/" cidr);

  nic = vlan: mac: [
    "-device virtio-net-pci,netdev=n${toString vlan},mac=${mac}"
    ''-netdev vde,id=n${toString vlan},sock="$QEMU_VDE_SOCKET_${toString vlan}"''
  ];
  mailV6 = "2a03:94e0:ffff:185:243:216:0:96";
  tsMac = "52:54:00:00:05:01";

  # Answers with the caller's address.
  echo = ports: {
    systemd.services = lib.genAttrs (map (p: "echo-${toString p}") ports) (name: {
      wantedBy = [ "multi-user.target" ];
      serviceConfig.ExecStart = "${pkgs.socat}/bin/socat TCP6-LISTEN:${lib.removePrefix "echo-" name},ipv6only=0,fork,reuseaddr EXEC:${pkgs.writeShellScript "peer" "echo $SOCAT_PEERADDR"}";
    });
  };

  # A node with static addresses, one list per NIC.
  plain = vlans: addresses: {
    virtualisation.vlans = vlans;
    networking = {
      useNetworkd = true;
      useDHCP = false;
      firewall.enable = false;
    };
    systemd.network.networks = lib.listToAttrs (
      lib.imap1 (
        i: address:
        lib.nameValuePair "01-eth${toString i}" {
          matchConfig.Name = "eth${toString i}";
          inherit address;
          networkConfig.IPv6AcceptRA = false;
        }
      ) addresses
    );
    environment.systemPackages = [ pkgs.socat ];
  };

  # v4 through gw, v6 through the host, as Incus hands them out.
  guest =
    vlan: segment: host:
    lib.mkMerge [
      (plain
        [ vlan ]
        [
          [
            "10.60.${segment}.${host}/24"
            "2a03:94e0:200d:${segment}::${host}/64"
          ]
        ]
      )
      {
        systemd.network.networks."01-eth1".routes = [
          { Gateway = "10.60.${segment}.1"; }
          { Gateway = "2a03:94e0:200d:${segment}::1"; }
        ];
      }
      (echo [
        25
        80
        443
      ])
    ];
in
pkgs.testers.runNixOSTest {
  name = "gw-giga";
  node.specialArgs = { inherit inputs; };

  nodes.gw = {
    imports = [
      inputs.tailscale.nixosModules.default
      ../common/firewall.nix
      ../common/network.nix
      ../common/tailscale.nix
      ../machines/gw.giga/mail.nix
      ../machines/gw.giga/network.nix
      (echo [
        22
        80
      ])
    ];
    # agenix stand-in.
    options.age.secrets = lib.mkOption { type = lib.types.attrsOf lib.types.anything; };

    config = {
      age.secrets.tailscale-preauthkey.path = "/dev/null";
      networking.domain = "giga.fap.no";
      services.tailscale = {
        exitNode = true;
        relayServerPort = net.relay_port;
      };
      systemd.services = lib.genAttrs [ "tailscaled" "tailscaled-autoconnect" "tailscaled-set" ] (_: {
        enable = false;
      });
      networking.nftables.tables.tailscaled-rules = {
        family = "inet";
        content = ''
          chain forward {
            type filter hook forward priority filter; policy accept;
            iifname "tailscale0" meta mark set meta mark & 0xff00ffff ^ 0x40000
          }
          chain postrouting {
            type nat hook postrouting priority srcnat; policy accept;
            meta mark & 0xff0000 == 0x40000 masquerade
          }
        '';
      };

      # Real MACs, so the host's own .link files name the NICs.
      virtualisation.vlans = lib.mkForce [ ];
      virtualisation.qemu.networkingOptions = lib.mkForce [ ];
      virtualisation.qemu.options =
        nic 1 net.segments.internal.mac
        ++ nic 2 net.segments.agent.mac
        ++ nic 3 net.wan.mac
        ++ nic 4 net.wan6.mac
        ++ nic 5 tsMac;
      systemd.network.links."10-ts" = {
        matchConfig.MACAddress = tsMac;
        linkConfig.Name = "tailscale0";
      };
      systemd.network.networks."40-ts" = {
        matchConfig.Name = "tailscale0";
        address = [
          "100.64.0.1/10"
          "fd7a:115c:a1e0::1/48"
        ];
      };
      # The host's own network for it tells networkd to leave it alone.
      systemd.network.networks."50-tailscale".enable = false;
      environment.systemPackages = [ pkgs.socat ];
    };
  };

  nodes.net = {
    imports = [
      (plain
        [
          1
          2
          3
          4
        ]
        [
          [ "2a03:94e0:200d:10::1/64" ]
          [ "2a03:94e0:200d:20::1/64" ]
          [
            "${net.wan.gateway4}/24"
            "2a03:94e0:ffff:185:243:216:0:1/118"
            "${mailV6}/118"
          ]
          [ "${net.wan6.gateway6}/64" ]
        ]
      )
      (echo [
        22
        25
        80
        443
        465
        993
      ])
    ];
    boot.kernel.sysctl."net.ipv6.conf.all.forwarding" = 1;
    # The internet, and a private network behind the WAN.
    systemd.network.netdevs.inet.netdevConfig = {
      Kind = "dummy";
      Name = "inet";
    };
    systemd.network.networks.inet = {
      matchConfig.Name = "inet";
      address = [
        "203.0.113.10/32"
        "192.168.0.10/32"
        "2001:db8::10/128"
      ];
    };
  };

  nodes.web = guest 1 "10" "17";
  nodes.agent = guest 2 "20" "16";

  nodes.peer = {
    imports = [
      (plain
        [ 5 ]
        [
          [
            "100.64.0.2/10"
            "fd7a:115c:a1e0::2/48"
          ]
        ]
      )
      (echo [ 80 ])
    ];
    systemd.network.networks."01-eth1".routes = [
      { Gateway = "100.64.0.1"; }
      { Gateway = "fd7a:115c:a1e0::1"; }
    ];
  };

  testScript = ''
    import ipaddress

    public4, public6 = "${addr net.wan.address4}", "${addr net.wan6.address6}"
    inet4, inet6 = "203.0.113.10", "[2001:db8::10]"

    def connect(host, port):
        return f"socat -T3 - TCP:{host}:{port},connect-timeout=3 </dev/null | grep ."

    def reaches(node, host, port, sees=None):
        out = node.wait_until_succeeds(connect(host, port), timeout=60).strip()
        if sees is None:
            return
        caller = ipaddress.ip_address(out.strip("[]"))
        caller = getattr(caller, "ipv4_mapped", None) or caller
        t.assertTrue(caller == ipaddress.ip_address(sees), f"{host} saw {caller}, not {sees}")

    def blocked(node, host, port):
        node.fail(connect(host, port))

    start_all()
    for m in gw, net, web, agent, peer:
        m.wait_for_unit("multi-user.target")
    gw.wait_for_open_port(25)

    with subtest("exit traffic leaves with gw's addresses"):
        reaches(peer, inet4, 80, public4)
        reaches(peer, inet6, 80, public6)
        peer.succeed("ping -c1 -W3 203.0.113.10", "ping -c1 -W3 2001:db8::10")

    with subtest("exit users send no mail as the fleet"):
        for host in inet4, inet6:
            reaches(net, host, 25)
            blocked(peer, host, 25)
        # gw's own relay, by its public addresses.
        for host in public4, f"[{public6}]":
            blocked(peer, host, 25)
        # By its tailnet address the tailnet policy decides.
        reaches(peer, "100.64.0.1", 25)
        reaches(peer, "[fd7a:115c:a1e0::1]", 25)

    with subtest("gw's public addresses serve exit users only the public proxy"):
        for host in public4, f"[{public6}]":
            reaches(peer, host, 80)
            blocked(peer, host, 22)
        reaches(peer, "100.64.0.1", 22)

    with subtest("exit users do not reach the segments or the site"):
        for guest, v4, v6 in (web, "10.60.10.17", "2a03:94e0:200d:10::17"), (agent, "10.60.20.16", "2a03:94e0:200d:20::16"):
            reaches(guest, inet4, 80, public4)
            # Up, and open to others.
            for port in 80, 443:
                reaches(net, f"[{v6}]", port)
                blocked(peer, v4, port)
                blocked(peer, f"[{v6}]", port)
            peer.fail(f"ping -c1 -W3 {v4}")
            peer.fail(f"ping -c1 -W3 {v6}")
        for v6 in "2a03:94e0:200d:f000::ffff", "2a03:94e0:ffff:185:243:216:0:1":
            for port in 80, 443, 465, 993:
                blocked(peer, f"[{v6}]", port)
            peer.fail(f"ping -c1 -W3 {v6}")

    # IPv4 is not covered: there tailscaled's own filter decides.
    with subtest("exit users reach mail.giga over v6, for mail clients only"):
        for port in 443, 465, 993:
            reaches(peer, "[${mailV6}]", port, public6)
        for port in 22, 25, 80:
            reaches(gw, "[${mailV6}]", port, public6)
            blocked(peer, "[${mailV6}]", port)

    with subtest("no private network behind the WAN"):
        reaches(gw, "192.168.0.10", 80, public4)
        for node in peer, web, agent:
            blocked(node, "192.168.0.10", 80)

    with subtest("guests keep what they had"):
        for guest, other in (web, "10.60.20.16"), (agent, "10.60.10.17"):
            blocked(guest, inet4, 25)
            blocked(guest, other, 80)
            blocked(guest, "100.64.0.2", 80)
            guest.fail(f"ping -c1 -W3 {other}")
            reaches(guest, inet6, 80)

    with subtest("gw routes no v6 for guests, not even ping"):
        mac = gw.succeed("cat /sys/class/net/lan-agent/address").strip()
        agent.succeed(
            f"ip -6 neigh replace fe80::1 lladdr {mac} dev eth1 nud permanent",
            "ip -6 route add 2001:db8::10 via fe80::1 dev eth1",
            "ip -6 route add fd7a:115c:a1e0::/48 via fe80::1 dev eth1",
            "ip -6 route add 2a03:94e0:200d:10::/64 via fe80::1 dev eth1",
        )
        for host in "2001:db8::10", "fd7a:115c:a1e0::2", "2a03:94e0:200d:10::17":
            agent.fail(f"ping -c1 -W3 {host}")
        peer.succeed("ping -c1 -W3 fd7a:115c:a1e0::1")

    with subtest("nothing reaches the tailnet through wan6"):
        net.succeed(f"ip -6 route add fd7a:115c:a1e0::/48 via {public6}")
        net.fail("ping -c1 -W3 fd7a:115c:a1e0::2")
        blocked(net, "[fd7a:115c:a1e0::2]", 80)
  '';
}

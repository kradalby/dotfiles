# common/exit-guard.nix on an exit node that also routes a subnet. `peer` is a
# tailnet client that uses it, over a NIC named tailscale0; `net` is the
# internet. tailscaled does not run: the script adds the accept it puts first
# in INPUT. Its own filter, which already keeps exit users off private
# addresses, is not covered.
{ pkgs, inputs }:
let
  inherit (pkgs) lib;

  static =
    addresses4: addresses6:
    let
      parse =
        cidr:
        let
          parts = lib.splitString "/" cidr;
        in
        {
          address = lib.head parts;
          prefixLength = lib.toInt (lib.last parts);
        };
    in
    {
      ipv4.addresses = lib.mkForce (map parse addresses4);
      ipv6.addresses = lib.mkForce (map parse addresses6);
    };

  listen = name: args: {
    systemd.services."listen-${name}" = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig.ExecStart = "${pkgs.socat}/bin/socat ${args}";
    };
  };
  # Says hello.
  tcp =
    port:
    listen "tcp-${toString port}" "-U TCP6-LISTEN:${toString port},ipv6only=0,fork,reuseaddr EXEC:'${pkgs.coreutils}/bin/echo hello'";
  # Keeps what it gets: a reply could leave from another of the host's addresses.
  udp =
    port:
    listen "udp-${toString port}" "-u UDP6-RECV:${toString port},ipv6only=0 OPEN:/run/udp-${toString port},creat,append";
in
pkgs.testers.runNixOSTest {
  name = "exit-guard";
  node.specialArgs = { inherit inputs; };

  nodes.gate = {
    imports = [
      inputs.tailscale.nixosModules.default
      ../common/firewall.nix
      ../common/tailscale.nix
      (tcp 80)
      (tcp 9090)
      (udp 3478)
      (udp 9094)
    ];
    # agenix stand-in.
    options.age.secrets = lib.mkOption { type = lib.types.attrsOf lib.types.anything; };

    config = {
      age.secrets.tailscale-preauthkey.path = "/dev/null";
      services.tailscale = {
        exitNode = true;
        advertiseRoutes = [ "10.65.0.0/24" ];
      };
      systemd.services = lib.genAttrs [ "tailscaled" "tailscaled-autoconnect" "tailscaled-set" ] (_: {
        enable = false;
      });

      virtualisation.interfaces = {
        wan.vlan = 1;
        tailscale0.vlan = 2;
      };
      networking = {
        domain = "fap.no";
        firewall = {
          allowedTCPPorts = [ 80 ];
          allowedUDPPorts = [ 3478 ];
          interfaces.tailscale0.allowedTCPPorts = [ 9090 ];
        };
        interfaces.wan = static [ "203.0.113.1/24" "10.65.0.26/24" ] [ "2001:db8::1/64" ];
        # The second of each is a Tailscale Service, as a host holds one that
        # tailscaled does not serve itself.
        interfaces.tailscale0 =
          static
            [ "100.64.0.1/10" "100.64.0.9/32" ]
            [ "fd7a:115c:a1e0::1/48" "fd7a:115c:a1e0::9/128" ];
      };
    };
  };

  nodes.net = {
    imports = [ (tcp 9090) ];
    virtualisation.interfaces.wan.vlan = 1;
    environment.systemPackages = [ pkgs.socat ];
    networking = {
      firewall.enable = false;
      interfaces.wan = lib.recursiveUpdate (static [ "203.0.113.10/24" ] [ "2001:db8::10/64" ]) {
        ipv4.routes = [
          {
            address = "100.64.0.0";
            prefixLength = 10;
            via = "203.0.113.1";
          }
        ];
        ipv6.routes = [
          {
            address = "fd7a:115c:a1e0::";
            prefixLength = 48;
            via = "2001:db8::1";
          }
        ];
      };
    };
  };

  nodes.peer = {
    virtualisation.interfaces.ts.vlan = 2;
    environment.systemPackages = [ pkgs.socat ];
    networking = {
      firewall.enable = false;
      # By prefix: the test's own NIC has a default route too.
      interfaces.ts = lib.recursiveUpdate (static [ "100.64.0.2/10" ] [ "fd7a:115c:a1e0::2/48" ]) {
        ipv4.routes =
          map
            (address: {
              inherit address;
              prefixLength = 24;
              via = "100.64.0.1";
            })
            [
              "203.0.113.0"
              "10.65.0.0"
            ];
        ipv6.routes = [
          {
            address = "2001:db8::";
            prefixLength = 64;
            via = "fd7a:115c:a1e0::1";
          }
        ];
      };
    };
  };

  testScript = ''
    import time

    public = ["203.0.113.1", "[2001:db8::1]"]
    internet = ["203.0.113.10", "[2001:db8::10]"]
    by_policy = ["100.64.0.1", "[fd7a:115c:a1e0::1]", "100.64.0.9", "[fd7a:115c:a1e0::9]", "10.65.0.26"]

    sent = 0

    def connect(host, port):
        return f"socat -T3 - TCP:{host}:{port},connect-timeout=3 </dev/null | grep hello"

    def send(node, host, port):
        """Sends a datagram; returns the command that finds it on the gate."""
        global sent
        sent += 1
        node.succeed(f"echo packet-{sent}. | socat -u - UDP:{host}:{port}")
        return f"grep -F packet-{sent}. /run/udp-{port}"

    def reaches(node, host, tcp, udp=None):
        node.wait_until_succeeds(connect(host, tcp), timeout=60)
        if udp:
            gate.wait_until_succeeds(send(node, host, udp), timeout=10)

    def blocked(node, host, tcp, udp):
        node.fail(connect(host, tcp))
        arrived = send(node, host, udp)
        time.sleep(1)
        gate.fail(arrived)

    def same_as_the_internet():
        for node in net, peer:
            for host in public:
                reaches(node, host, 80, 3478)
                node.succeed(f"ping -c1 -W3 {host.strip('[]')}")
                blocked(node, host, 9090, 9094)

    start_all()
    for m in gate, net, peer:
        m.wait_for_unit("multi-user.target")
    for cmd in "iptables", "ip6tables":
        gate.succeed(
            f"{cmd} -N ts-input",
            f"{cmd} -A ts-input -i tailscale0 -j ACCEPT",
            f"{cmd} -I INPUT -j ts-input",
        )

    with subtest("an exit user reaches the internet"):
        for host in internet:
            reaches(peer, host, 9090)

    with subtest("on public addresses an exit user gets what the internet gets"):
        same_as_the_internet()

    with subtest("tailnet, service and routed subnet addresses are left to the policy"):
        for host in by_policy:
            reaches(peer, host, 9090, 9094)

    with subtest("it is the guard that blocks"):
        for cmd in "iptables", "ip6tables":
            gate.succeed(f"{cmd} -t mangle -D INPUT -i tailscale0 -j exit-guard")
        for host in public:
            reaches(peer, host, 9090, 9094)

    with subtest("a firewall reload puts it back, once"):
        gate.succeed("systemctl reload firewall", "systemctl reload firewall")
        same_as_the_internet()
        for cmd in "iptables", "ip6tables":
            jumps = gate.succeed(f"{cmd} -t mangle -S INPUT | grep -c exit-guard").strip()
            t.assertEqual(jumps, "1")
  '';
}

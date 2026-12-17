{ pkgs, inputs }:
# modules/headscales.nix on a host with three instances, a stand-in for gw.giga
# at its real address and a tailnet peer on an interface named tailscale0:
# each CLI wrapper reaches only its own server whatever the environment, each
# host port reaches its own container and only from where it should, nothing
# reaches a container any other way, containers reach only the LAN, a member
# of group headscale (as Litestream is) can use the database but not the
# admin socket, and state survives a container restart.
let
  lib = pkgs.lib;
  # Read as the module reads it.
  gwAddress = lib.head (
    lib.splitString "/" (lib.importJSON ../machines/gw.giga/network.json).segments.internal.address4
  );
  # Any other host on the segment.
  lanPeer = "10.60.10.99";
  hostLan = "10.60.10.16";
  hostTailnet = "100.64.0.1";
  peerTailnet = "100.64.0.2";
  derpMap = pkgs.writeText "derp.json" (
    builtins.toJSON {
      regions."900" = {
        regionid = 900;
        regioncode = "test";
        regionname = "test";
        nodes = [
          {
            name = "900a";
            regionid = 900;
            hostname = "derp.example.com";
          }
        ];
      };
    }
  );
  instances = {
    alpha = 1;
    beta = 2;
    gamma = 3;
  };
  # Serves /who with the node's name on a port, to tell where a connection landed.
  whoami = name: port: {
    systemd.services."whoami-${toString port}" = {
      wantedBy = [ "multi-user.target" ];
      script = ''
        mkdir -p /run/whoami && echo ${name} >/run/whoami/who
        exec ${pkgs.python3}/bin/python3 -m http.server ${toString port} --directory /run/whoami
      '';
    };
    networking.firewall.allowedTCPPorts = [ port ];
  };
in
pkgs.testers.runNixOSTest {
  name = "headscales";

  node.specialArgs = { inherit inputs; };

  nodes.host =
    { lib, pkgs, ... }:
    {
      imports = [ ../modules/headscales.nix ];
      options.my.lan = lib.mkOption { type = lib.types.str; };
      config = {
        my.lan = "eth1";
        virtualisation.memorySize = 2048;
        virtualisation.vlans = [
          1
          2
        ];
        networking.interfaces.eth1.ipv4.addresses = lib.mkForce [
          {
            address = hostLan;
            prefixLength = 24;
          }
        ];
        # Becomes tailscale0 in the test script.
        networking.interfaces.eth2.ipv4.addresses = lib.mkForce [ ];
        environment.systemPackages = [ pkgs.sqlite ];

        services.headscales = lib.mkMerge [
          (lib.mapAttrs (name: id: {
            inherit id;
            serverUrl = "https://${name}.example.com";
            baseDomain = "${name}.tailnet.example";
            # No internet in the VM, and headscale refuses an empty DERP map.
            settings.derp = {
              urls = [ ];
              paths = [ derpMap ];
            };
          }) instances)
          # Exercises the secret bind mounts and what they drive, with files
          # as private as agenix makes them.
          {
            gamma.dnsApiKeyFile = "/etc/headscale-test-dns-key";
            gamma.noiseKeyFile = "/etc/headscale-test-noise-key";
          }
        ];
        environment.etc."headscale-test-dns-key" = {
          text = "not-a-key";
          mode = "0400";
          user = "headscale";
        };
        environment.etc."headscale-test-noise-key" = {
          text = "privkey:${lib.strings.replicate 32 "11"}";
          mode = "0400";
          user = "headscale";
        };

        users.users.backup = {
          isNormalUser = true;
          extraGroups = [ "headscale" ];
        };
      };
    };

  nodes.gw =
    { lib, ... }:
    {
      imports = [ (whoami "gw" 9091) ];
      networking.interfaces.eth1.ipv4.addresses = lib.mkForce [
        {
          address = gwAddress;
          prefixLength = 24;
        }
        {
          address = lanPeer;
          prefixLength = 24;
        }
      ];
      networking.interfaces.eth1.ipv4.routes = [
        {
          address = "100.64.0.0";
          prefixLength = 10;
          via = hostLan;
        }
      ];
    };

  # A tailnet peer such as core.oracldn's Prometheus.
  nodes.peer =
    { lib, ... }:
    {
      imports = [ (whoami "peer" 8081) ];
      virtualisation.vlans = [ 2 ];
      networking.interfaces.eth1.ipv4.addresses = lib.mkForce [
        {
          address = peerTailnet;
          prefixLength = 10;
        }
      ];
      networking.interfaces.eth1.ipv4.routes = [
        {
          address = "10.60.10.0";
          prefixLength = 24;
          via = hostTailnet;
        }
      ];
    };

  testScript = ''
    instances = ${builtins.toJSON instances}
    gw_addr = "${gwAddress}"
    lan_peer = "${lanPeer}"
    host_lan = "${hostLan}"
    host_tailnet = "${hostTailnet}"
    peer_tailnet = "${peerTailnet}"

    def http(id):
        return 8080 + id

    def metrics(id):
        return 9090 + id

    def key(url):
        return f"curl -sf --max-time 5 '{url}/key?v=200'"

    start_all()
    host.succeed(
        "ip link set eth2 down",
        "ip link set eth2 name tailscale0",
        f"ip addr add {host_tailnet}/10 dev tailscale0",
        "ip link set tailscale0 up",
    )
    for name in instances:
        host.wait_for_unit(f"container@{name}.service")
        host.wait_until_succeeds(f"headscale-{name} users list", timeout=120)
    gw.wait_for_unit("whoami-9091.service")
    peer.wait_for_unit("whoami-8081.service")
    curl = host.succeed("readlink -f $(command -v curl)").strip()

    with subtest("each CLI talks to its own server"):
        for name in instances:
            host.succeed(f"headscale-{name} users create only-{name}")
        for name in instances:
            users = host.succeed(f"headscale-{name} users list")
            for other in instances:
                assert (f"only-{other}" in users) == (other == name), f"{name}: {users}"
            running = host.succeed(f"headscale-{name} generate config --running")
            assert f"base_domain: {name}.tailnet.example" in running, running

    with subtest("the environment and config files cannot redirect a CLI"):
        beta = "unix_socket: /var/lib/headscales/beta/run/headscale.socket"
        host.succeed(
            "mkdir -p /etc/headscale /root/.config/headscale",
            f"echo '{beta}' >/etc/headscale/config.yaml",
            f"echo '{beta}' >/root/.config/headscale/config.yaml",
            f"echo '{beta}' >/root/config.yaml",
        )
        users = host.succeed(
            "cd /root && HEADSCALE_CLI_ADDRESS=https://beta.invalid HEADSCALE_CLI_API_KEY=x"
            " HEADSCALE_UNIX_SOCKET=/var/lib/headscales/beta/run/headscale.socket"
            " HEADSCALE_CONFIG=/root/config.yaml headscale-alpha users list"
        )
        assert "only-alpha" in users and "only-beta" not in users, users
        host.succeed("rm -r /etc/headscale /root/.config/headscale /root/config.yaml")

    with subtest("gamma gets its secrets: DNS-01 settings and the noise key"):
        running = host.succeed("headscale-gamma generate config --running")
        assert "file:/etc/headscale-test-dns-key" in running, running
        host.succeed("nixos-container run gamma -- runuser -u headscale -- cat /etc/headscale-test-dns-key | grep -x not-a-key")
        host.fail("nixos-container run gamma -- sh -c 'echo x >/etc/headscale-test-noise-key'")
        # The given key is used: no generated one, and the served key differs.
        host.succeed("test ! -e /var/lib/headscales/gamma/noise_private.key")
        host.succeed("test -e /var/lib/headscales/alpha/noise_private.key")

    with subtest("each HTTP port reaches its own container, from gw only"):
        keys = {name: host.succeed(key(f"http://10.250.{id}.2:8080")) for name, id in instances.items()}
        assert len(set(keys.values())) == len(instances), keys
        for name, id in instances.items():
            served = gw.succeed(key(f"http://{host_lan}:{http(id)}"))
            assert served == keys[name], f"{name}: {served} != {keys[name]}"
            gw.fail(f"curl -sf --max-time 5 --interface {lan_peer} http://{host_lan}:{http(id)}/health")
            gw.fail(f"curl -sf --max-time 5 http://{host_lan}:{metrics(id)}/metrics")
            # Only on the LAN interface.
            peer.fail(f"curl -sf --max-time 5 http://{host_tailnet}:{http(id)}/health")

    with subtest("each metrics port reaches its own container, from tailscale0 only"):
        host.succeed("systemctl stop container@beta.service")
        for name, id in instances.items():
            cmd = f"curl -sf --max-time 5 http://{host_tailnet}:{metrics(id)}/metrics -o /tmp/m && grep -q headscale_nodestore_nodes /tmp/m"
            if name == "beta":
                peer.fail(cmd)
                gw.fail(f"curl -sf --max-time 5 http://{host_lan}:{http(id)}/health")
            else:
                peer.succeed(cmd)
                gw.succeed(f"curl -sf --max-time 5 http://{host_lan}:{http(id)}/health")
        host.succeed("systemctl start container@beta.service")
        host.wait_until_succeeds("headscale-beta users list | grep -q only-beta", timeout=120)

    with subtest("transit traffic on the forwarded ports is left alone"):
        out = peer.succeed(f"curl -sf --max-time 5 http://{gw_addr}:9091/who")
        assert out.strip() == "gw", out
        out = gw.succeed(f"curl -sf --max-time 5 --interface {gw_addr} http://{peer_tailnet}:8081/who")
        assert out.strip() == "peer", out

    with subtest("nothing reaches a container except through the forwards"):
        gw.succeed("ip route add 10.250.0.0/16 via " + host_lan)
        for src in [gw_addr, lan_peer]:
            for port in [8080, 9090]:
                gw.fail(f"curl -s --max-time 5 --interface {src} http://10.250.1.2:{port}/health")
        for port in [8080, 9090]:
            host.fail(f"nixos-container run beta -- {curl} -s --max-time 5 http://10.250.1.2:{port}/health")

    with subtest("containers reach the LAN, not the tailnet"):
        out = host.succeed(f"nixos-container run beta -- {curl} -sf --max-time 5 http://{gw_addr}:9091/who")
        assert out.strip() == "gw", out
        host.fail(f"nixos-container run beta -- {curl} -s --max-time 5 http://{peer_tailnet}:8081/who")

    with subtest("group headscale can use the database but not the socket"):
        for name in instances:
            d = f"/var/lib/headscales/{name}"
            for f in ["db.sqlite", "db.sqlite-wal"]:
                host.succeed(f"stat -c %G {d}/{f} | grep -x headscale")
                host.succeed(f"sudo -u backup test -w {d}/{f}")
            out = host.succeed(f"sudo -u backup sqlite3 {d}/db.sqlite 'select name from users'")
            assert out.strip() == f"only-{name}", out
            host.succeed(f"sudo -u backup touch {d}/.probe")
            host.succeed(f"stat -c %G {d}/.probe | grep -x headscale")
            host.fail(f"sudo -u backup headscale-{name} users list")
            host.fail(f"sudo -u backup test -e {d}/run/headscale.socket")
  '';
}

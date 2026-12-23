{ pkgs, inputs }:
# gw.giga at its real address and a tailnet peer around modules/headscales.nix; the
# subtests name what is checked. Neither tailscaled's own firewall rules nor
# Litestream run here.
let
  lib = pkgs.lib;
  # Read as the module reads it.
  gwAddress = lib.head (
    lib.splitString "/" (lib.importJSON ../machines/gw.giga/network.json).segments.internal.address4
  );
  # Any other host on the segment.
  lanPeer = "10.60.10.99";
  # Stands in for the internet, on gw (TEST-NET-2).
  public = "198.51.100.1";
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
  instance = name: id: {
    inherit id;
    serverUrl = "https://${name}.example.com";
    baseDomain = "${name}.tailnet.example";
    # No internet in the VM, and headscale refuses an empty DERP map.
    settings.derp = {
      urls = [ ];
      paths = [ derpMap ];
    };
  };
  noiseKeyHex = lib.strings.replicate 32 "11";
  # What gamma must serve as its identity: the X25519 public key of the fixture.
  noisePublic =
    pkgs.runCommand "headscale-test-noise-public" { nativeBuildInputs = [ pkgs.wireguard-tools ]; }
      ''
        echo ${noiseKeyHex} | ${pkgs.xxd}/bin/xxd -r -p | base64 | wg pubkey | base64 -d | ${pkgs.xxd}/bin/xxd -p -c 32 >$out
      '';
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
        # The host's state dataset. The script creates the pool, then the dataset.
        virtualisation.fileSystems."/var/lib/headscales" =
          (import ../machines/headscale.giga/storage.nix { }).fileSystems."/var/lib/headscales";
        virtualisation.emptyDiskImages = [ 1024 ];
        boot.supportedFilesystems = [ "zfs" ];
        boot.kernelParams = [ "zfs.zfs_arc_max=${toString (256 * 1024 * 1024)}" ];
        networking.hostId = "8e7a1c00";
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

        networking.interfaces.eth1.ipv4.routes = [
          {
            address = public;
            prefixLength = 32;
            via = gwAddress;
          }
        ];
        services.headscales = lib.mkMerge [
          (lib.mapAttrs instance instances)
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
          text = "privkey:${noiseKeyHex}";
          mode = "0400";
          user = "headscale";
        };

        users.users.backup = {
          isNormalUser = true;
          extraGroups = [ "headscale" ];
        };

        # An added instance whose guard rules fail to load (the reload fails
        # as iptables-restore would): it must stay down, the rest guarded.
        specialisation.grow.configuration = {
          services.headscales.delta = instance "delta" 4;
          systemd.services.headscales-guard.serviceConfig.ExecReload =
            lib.mkForce "${pkgs.coreutils}/bin/false";
        };
        # The fix: the same four instances, the reload working.
        specialisation.grown.configuration.services.headscales.delta = instance "delta" 4;

        # The last instance removed: its guard has to go with it.
        specialisation.empty.configuration = {
          services.headscales = lib.mkForce { };
          users.groups.headscale = { };
          environment.etc."headscale-test-dns-key".enable = false;
          environment.etc."headscale-test-noise-key".enable = false;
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
        {
          address = public;
          prefixLength = 32;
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

    with subtest("without the state dataset nothing starts or writes"):
        host.wait_for_unit("multi-user.target")
        # As on the host: the pool is imported, only the dataset is missing.
        host.succeed(
            "zpool create -O mountpoint=none rpool /dev/vdb",
            "zfs create -o canmount=off -o mountpoint=none rpool/data",
        )
        host.fail("systemctl start var-lib-headscales.mount")
        state = host.succeed("systemctl show -P ActiveState var-lib-headscales.mount").strip()
        assert state == "failed", state
        host.fail("systemctl start container@alpha.service")
        # Its own refusal, not a missing command.
        out = host.fail("headscales-state-alpha hold 2>&1")
        assert "is not mounted" in out, out
        for name in instances:
            host.succeed(f"systemctl show -P Requires container@{name} | grep -qw var-lib-headscales.mount")
            started = host.succeed(f"systemctl show -P ExecMainStartTimestampMonotonic container@{name}").strip()
            assert started == "0", f"{name} ran: {started}"
        host.fail("mountpoint -q /var/lib/headscales")
        # find fails on a missing path, so only an empty directory passes.
        listing = host.succeed("find /var/lib/headscales -mindepth 1")
        assert listing == "", listing

    host.succeed(
        "zfs create -o mountpoint=/var/lib/headscales rpool/data/headscales",
        "findmnt -no SOURCE /var/lib/headscales | grep -qx rpool/data/headscales",
        "systemctl is-active var-lib-headscales.mount",
        # Mounted, the same command sets up the state dir.
        "headscales-state-alpha",
        "test $(stat -c %a:%U /var/lib/headscales/alpha) = 3770:headscale",
        "test -f /var/lib/headscales/alpha/db.sqlite",
    )
    for name in instances:
        host.succeed(f"systemctl start container@{name}.service")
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
        # The given key is used: no generated one, and it is what gamma serves.
        host.succeed("test ! -e /var/lib/headscales/gamma/noise_private.key")
        host.succeed("test -e /var/lib/headscales/alpha/noise_private.key")
        served = host.succeed(key("http://10.250.3.2:8080"))
        public = open("${noisePublic}").read().strip()
        assert f'"publicKey":"mkey:{public}"' in served, f"{served} != {public}"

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
        for name, id in instances.items():
            base = f"http://{host_tailnet}:{metrics(id)}"
            # A sample, not only the HELP/TYPE lines.
            peer.succeed(f"curl -sf --max-time 5 {base}/metrics -o /tmp/m && grep -qE '^headscale_nodestore_nodes(\\{{.*\\}})? [0-9]' /tmp/m")
            # The debug listener's config names the server it belongs to.
            config = peer.succeed(f"curl -sf --max-time 5 {base}/debug/config")
            for other in instances:
                assert (f"{other}.example.com" in config) == (other == name), f"{name}: {config}"

    with subtest("state survives a container restart"):
        host.succeed("systemctl restart container@beta.service")
        host.wait_until_succeeds("headscale-beta users list | grep -q only-beta", timeout=120)

    with subtest("a fenced instance does not start, or set up its state, until the fence goes"):
        # hold fences and stops it. The state setup would put the mode back
        # to 3770. Five digits: chmod keeps a directory's setgid bit otherwise.
        host.succeed(
            "headscales-state-beta hold",
            "test $(cat /var/lib/headscales/beta/.fenced) = lost-state",
            "chmod 00700 /var/lib/headscales/beta",
        )
        state = host.succeed("systemctl show -P ActiveState container@beta").strip()
        assert state == "inactive", state
        host.fail("systemctl restart container@beta.service")
        host.succeed("journalctl -u container@beta | grep -q 'held by: lost-state'")
        state = host.succeed("systemctl show -P ActiveState container@beta").strip()
        assert state != "active", state
        host.succeed("test $(stat -c %a /var/lib/headscales/beta) = 700")
        host.succeed(
            "rm /var/lib/headscales/beta/.fenced",
            "systemctl reset-failed container@beta.service",
            "systemctl start container@beta.service",
            "test $(stat -c %a /var/lib/headscales/beta) = 3770",
        )
        host.wait_until_succeeds("headscale-beta users list | grep -q only-beta", timeout=120)

    with subtest("transit traffic on the forwarded ports is left alone"):
        out = peer.succeed(f"curl -sf --max-time 5 http://{gw_addr}:9091/who")
        assert out.strip() == "gw", out
        out = gw.succeed(f"curl -sf --max-time 5 --interface {gw_addr} http://{peer_tailnet}:8081/who")
        assert out.strip() == "peer", out

    def drops(rule):
        out = host.succeed(f"iptables -w -t mangle -nvxL headscales-fwd | grep '/\\* {rule} \\*/'")
        return sum(int(line.split()[0]) for line in out.splitlines())

    def in_beta(url):
        return f"nixos-container run beta -- {curl} -sf --max-time 5 {url}"

    # Before any route back to the containers: gw can answer only the host's
    # LAN address, so a reply proves the masquerade.
    with subtest("containers reach public addresses only"):
        out = host.succeed(in_beta("http://${public}:9091/who"))
        assert out.strip() == "gw", out
        for dst, rule in [(f"{gw_addr}:9091", "beta private"), (f"{peer_tailnet}:8081", "beta out")]:
            before = drops(rule)
            host.fail(in_beta(f"http://{dst}/who"))
            assert drops(rule) > before, f"the guard did not drop {dst}"

    # Routes back to the containers, so a refusal below is the guard's, not a
    # missing route.
    gw.succeed("ip route add 10.250.0.0/16 via " + host_lan)
    peer.succeed("ip route add 10.250.0.0/16 via " + host_tailnet)

    # The guard's counter moves: the inner firewall did not decide.
    def direct_closed():
        before = drops("alpha in")
        for src in [gw_addr, lan_peer]:
            for port in [8080, 9090]:
                gw.fail(f"curl -s --max-time 5 --interface {src} http://10.250.1.2:{port}/health")
        for port in [8080, 9090]:
            peer.fail(f"curl -s --max-time 5 http://10.250.1.2:{port}/health")
            host.fail(in_beta(f"http://10.250.1.2:{port}/health"))
        assert drops("alpha in") >= before + 8, "the guard did not drop them"

    with subtest("nothing reaches a container except through the forwards"):
        direct_closed()

    def published_open():
        gw.wait_until_succeeds(f"curl -sf --max-time 5 http://{host_lan}:{http(1)}/health", timeout=30)
        peer.wait_until_succeeds(f"curl -sf --max-time 5 http://{host_tailnet}:{metrics(1)}/metrics -o /dev/null", timeout=30)

    # One jump, and each container's own start check (its exact rules, in the
    # kernel) passes.
    def guard_once(names=instances):
        jumps = host.succeed("iptables -w -t mangle -S FORWARD | grep -c headscales-fwd").strip()
        assert jumps == "1", f"{jumps} jumps"
        for name in names:
            host.succeed(f"$(systemctl cat container@{name} | grep -o '/nix/store/[^ ]*-headscales-guard-check-{name}')")

    with subtest("the guard holds across reloads and while the firewall is down"):
        for _ in range(2):
            host.succeed("systemctl reload firewall")
            # Before the guard reload, which could repair a lost hook.
            guard_once()
            direct_closed()
            host.succeed("systemctl reload headscales-guard")
            guard_once()
        published_open()
        # A failed firewall reload ends in the firewall's stop script.
        host.succeed("systemctl stop firewall")
        guard_once()
        direct_closed()
        host.succeed("systemctl start firewall")
        guard_once()
        published_open()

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
            # Its own entries only: the sticky bit keeps run/ where it is.
            host.succeed(f"sudo -u backup mv {d}/.probe {d}/.probe2")
            host.fail(f"sudo -u backup mv {d}/run {d}/run2")
            host.succeed(f"test -S {d}/run/headscale.socket", f"headscale-{name} users list")
            host.fail(f"sudo -u backup headscale-{name} users list")
            host.fail(f"sudo -u backup test -e {d}/run/headscale.socket")

    base = host.succeed("readlink -f /run/current-system").strip()

    with subtest("an added instance whose guard rules failed to load stays down"):
        host.fail(f"{base}/specialisation/grow/bin/switch-to-configuration test")
        # The unit's Restart= keeps retrying; every attempt stops at the check,
        # before ExecStart makes the link.
        host.succeed("journalctl -u container@delta | grep -q 'iptables: Bad rule'")
        state = host.succeed("systemctl show -P ActiveState container@delta").strip()
        assert state != "active", state
        links = host.succeed("ip -o link show")
        assert "ve-alpha" in links and "ve-delta" not in links, links
        host.succeed("systemctl is-active headscales-guard")
        rules = host.succeed("iptables -w -t mangle -S headscales-fwd")
        assert "ve-alpha" in rules and "ve-delta" not in rules, rules
        guard_once()
        direct_closed()
        published_open()

    with subtest("after a working reload the added instance comes up"):
        host.succeed("systemctl reset-failed container@delta.service")
        host.succeed(f"{base}/specialisation/grown/bin/switch-to-configuration test")
        host.succeed("systemctl start container@delta.service")
        host.wait_until_succeeds("headscale-delta users list", timeout=120)
        guard_once(list(instances) + ["delta"])
        served = gw.succeed(key(f"http://{host_lan}:{http(4)}"))
        assert served not in keys.values(), f"delta serves a sibling's key: {served}"
        host.succeed(f"{base}/bin/switch-to-configuration test")
        guard_once()

    with subtest("removing the last instance removes the guard"):
        host.succeed(f"{base}/specialisation/empty/bin/switch-to-configuration test")
        for unit in [f"container@{name}" for name in instances] + ["headscales-guard"]:
            state = host.succeed(f"systemctl show -P ActiveState {unit}").strip()
            assert state == "inactive", f"{unit}: {state}"
        mangle = host.succeed("iptables -w -t mangle -S")
        assert "-P FORWARD ACCEPT" in mangle and "headscales-fwd" not in mangle, mangle
        nat = host.succeed("iptables -w -t nat -S")
        assert "-P PREROUTING ACCEPT" in nat and "10.250." not in nat, nat
        links = host.succeed("ip -o link show")
        assert "lo:" in links and "ve-" not in links, links
  '';
}

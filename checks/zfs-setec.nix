# A dataset unlocked by setec, with the production modules around it: a reboot
# needs nobody; without the key server the service stays down, writes nothing to
# the root filesystem and comes up by itself later; a plain dataset moves over
# with its snapshots and its restic history. The key server is a stand-in for
# setec's API, the client is the real one.
{ pkgs, ... }:
let
  key = "5e7ec0de" + pkgs.lib.concatStrings (pkgs.lib.genList (_: "0123456789abcdef") 3) + "5e7ec0de";
  server = pkgs.writers.writePython3 "setec-stand-in" { flakeIgnore = [ "E501" ]; } ''
    import base64
    import http.server
    import json


    class Handler(http.server.BaseHTTPRequestHandler):
        def do_POST(self):
            size = int(self.headers["Content-Length"])
            assert json.loads(self.rfile.read(size))["Name"] == "app/zfs-key"
            value = base64.b64encode(b"${key}").decode()
            body = json.dumps({"Value": value, "Version": 1}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)


    http.server.HTTPServer(("", 80), Handler).serve_forever()
  '';
in
pkgs.testers.runNixOSTest {
  name = "zfs-setec";
  globalTimeout = 400;

  nodes.keys = {
    networking.firewall.allowedTCPPorts = [ 80 ];
    systemd.services.setec = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig.ExecStart = server;
    };
  };

  nodes.machine =
    { lib, ... }:
    {
      imports = [
        ../modules/restic-jobs.nix
        ../modules/restic-jobs-linux.nix
        ../modules/zfs-setec.nix
      ];

      # agenix, reduced to what restic-jobs.nix sets and reads.
      options.age.secrets = lib.mkOption {
        type = lib.types.attrsOf (
          lib.types.submodule {
            freeformType = lib.types.anything;
            options.path = lib.mkOption { default = "${pkgs.writeText "password" "vm-test"}"; };
          }
        );
      };

      config = {
        virtualisation.emptyDiskImages = [ 1024 ];
        boot.supportedFilesystems = [ "zfs" ];
        networking.hostId = "8e7a1c00";
        # The test disk has no by-id name.
        boot.zfs.devNodes = "/dev";
        # Not logged in; here for its place in the boot order.
        services.tailscale.enable = true;

        services.zfs-setec."rpool/data/app" = "app/zfs-key";
        systemd.services.zfs-key-rpool-data-app.environment.SETEC_SERVER = "http://keys";
        virtualisation.fileSystems."/var/lib/app" = {
          device = "rpool/data/app";
          fsType = "zfs";
          options = [
            "zfsutil"
            "nofail"
          ];
        };

        systemd.services.app = {
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            StateDirectory = "app";
            ExecStart = pkgs.writeShellScript "app" ''
              [ -e /var/lib/app/store ] || date +%s%N >/var/lib/app/store
              exec sleep infinity
            '';
          };
        };

        services.sanoid = {
          enable = true;
          datasets."rpool/data/app" = {
            autosnap = true;
            autoprune = true;
            hourly = 48;
            daily = 0;
            monthly = 0;
            yearly = 0;
          };
        };
        services.restic.jobs.local = {
          enable = true;
          secret = "restic";
          repository = "/srv/repo";
          initialize = true;
          snapshots."rpool/data/app" = [ "store" ];
        };
        # Only by hand, so the test decides when they run.
        systemd.timers = lib.genAttrs [ "sanoid" "restic-backups-local" ] (_: {
          enable = false;
        });
      };
    };

  testScript = ''
    KEY = "zfs-key-rpool-data-app.service"

    def state(unit):
        return machine.succeed(f"systemctl show -P ActiveState {unit}").strip()

    def backup(snapshot):
        """Back up the given new snapshot; restic's summary of it."""
        machine.succeed(
            f"zfs snapshot rpool/data/app@{snapshot}",
            "systemctl start restic-backups-local",
        )
        return machine.succeed("journalctl -u restic-backups-local -o cat | grep '^Files:' | tail -1")

    def app_waits():
        """Down, waiting, and nothing written where the dataset belongs."""
        machine.wait_until_succeeds(f"journalctl -b -u {KEY} | grep -q 'Scheduled restart job'")
        assert state("app") == "inactive", state("app")
        assert state(KEY) == "activating", state(KEY)
        machine.fail("mountpoint /var/lib/app")
        machine.succeed('test -z "$(ls -A /var/lib/app 2>/dev/null)"')

    start_all()
    keys.wait_for_open_port(80)
    # It looks a minute for the pool that is not there yet.
    machine.succeed("systemctl stop zfs-import-rpool")

    with subtest("no dataset: the service waits"):
        app_waits()

    with subtest("a plain dataset is refused"):
        machine.succeed(
            "systemctl stop app var-lib-app.mount",
            "zpool create -O mountpoint=none -O compression=zstd rpool /dev/vdb",
            "zfs create -o canmount=off -o mountpoint=none rpool/data",
            "zfs create -u -o mountpoint=/var/lib/app rpool/data/app",
        )
        machine.succeed("systemctl start --no-block app")
        app_waits()
        machine.succeed(f"systemctl stop app var-lib-app.mount {KEY}")

    with subtest("migration keeps files, snapshots and restic's parent"):
        machine.succeed(
            "zfs mount rpool/data/app",
            "echo plain >/var/lib/app/store",
            # Small enough for embedded blocks, which encryption does not have.
            "for i in $(seq 200); do echo tiny >/var/lib/app/tiny-$i; done",
            "head -c 50M /dev/urandom >/var/lib/app/big",
        )
        print(backup("one"))
        # The bulk goes while the service still runs, the rest while it is down.
        machine.succeed(
            "umask 077; SETEC_SERVER=http://keys ${pkgs.setec}/bin/setec get app/zfs-key >/run/key",
            "zfs send -R rpool/data/app@one | zfs receive -u -o encryption=aes-256-gcm"
            " -o keyformat=hex -o keylocation=file:///run/key rpool/data/app-new",
            "echo late >/var/lib/app/late",
            "umount /var/lib/app",
            "zfs snapshot rpool/data/app@two",
            "zfs send -R -I @one rpool/data/app@two | zfs receive -u rpool/data/app-new",
            "zfs set keylocation=prompt rpool/data/app-new",
            "rm /run/key",
            "zfs rename -u rpool/data/app rpool/data/app-plain",
            "zfs set -u canmount=noauto rpool/data/app-plain",
            "zfs rename -u rpool/data/app-new rpool/data/app",
            "systemctl start app",
        )
        assert machine.succeed("zfs get -Ho value encryption rpool/data/app").strip() == "aes-256-gcm"
        assert machine.succeed("findmnt -no SOURCE /var/lib/app").strip() == "rpool/data/app"
        assert machine.succeed("cat /var/lib/app/store /var/lib/app/late") == "plain\nlate\n"
        machine.succeed("zfs list rpool/data/app@one rpool/data/app@two")
        summary = backup("three")
        print(summary)
        assert "1 new," in summary and "0 changed," in summary and "202 unmodified" in summary, summary

    with subtest("a reboot unlocks without a person"):
        machine.shutdown()
        machine.start()
        machine.wait_for_unit("app.service", timeout=120)
        assert machine.succeed("cat /var/lib/app/store") == "plain\n"

    with subtest("the key is not on disk"):
        machine.succeed("sync")
        machine.fail("grep -rlF ${key} /var /run /etc /root /tmp")

    with subtest("key server down: no service, no new store, no hang"):
        machine.shutdown()
        keys.succeed("systemctl stop setec")
        machine.start()
        machine.wait_for_unit("tailscaled.service")
        app_waits()
        # The rest of the host is up, and still takes snapshots.
        machine.succeed("systemctl start sanoid")
        machine.wait_until_succeeds("zfs list -t snapshot rpool/data/app | grep autosnap")
        machine.fail("systemctl start restic-backups-local")
        machine.fail("mountpoint /run/backup/local/app")

    with subtest("key server back: the service comes up by itself"):
        keys.succeed("systemctl start setec")
        machine.wait_for_unit("app.service", timeout=120)
        assert machine.succeed("cat /var/lib/app/store") == "plain\n"
        machine.succeed("systemctl start restic-backups-local")
        machine.wait_for_unit("multi-user.target")
  '';
}

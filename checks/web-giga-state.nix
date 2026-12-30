# web.giga backs up a sanoid snapshot, not the live dataset. Runs the
# production module against a local repository: what restic holds must be what
# the snapshot held, and a missing, stale or incomplete snapshot must fail the job,
# but not stop the backup of the other apps. The files site is the second app.
{ pkgs, inputs, ... }:
pkgs.testers.runNixOSTest {
  name = "web-giga-state";

  node.specialArgs = { inherit inputs; };

  nodes.machine =
    { lib, ... }:
    {
      imports = [
        ../machines/web.giga/files.nix
        ../machines/web.giga/state.nix
        ../modules/restic-jobs.nix
        ../modules/restic-jobs-linux.nix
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
        my.web.stateful.app = [ "app.db" ];

        virtualisation.emptyDiskImages = [ 1024 ];
        boot.supportedFilesystems = [ "zfs" ];
        networking.hostId = "8e7a1c00";

        services.restic.jobs.tjoda = {
          repository = "/srv/repo";
          initialize = true;
        };
        # Only by hand, so the test decides which snapshot exists.
        systemd.timers =
          lib.genAttrs
            [
              "sanoid"
              "restic-backups-tjoda"
              "restic-backups-ldn"
              "restic-backups-jotta"
              "restic-prune-jotta"
            ]
            (_: {
              enable = false;
            });
        systemd.tmpfiles.rules = [ "d /var/lib/prometheus-node-exporter-textfile" ];
      };
    };

  testScript = ''
    machine.wait_for_unit("multi-user.target")
    machine.succeed(
        "zpool create -O mountpoint=none rpool /dev/vdb",
        "zfs create -o canmount=off -o mountpoint=none rpool/data",
        "zfs create -o mountpoint=/var/lib/app rpool/data/app",
        "mountpoint /var/lib/app",
    )

    # Not mounted yet: nginx must have refused to serve an empty directory.
    machine.fail("systemctl is-active nginx")
    machine.succeed(
        "zfs create -o mountpoint=/var/lib/files rpool/data/files",
        "mkdir -p /var/lib/files/tmp",
        "echo public >/var/lib/files/tmp/report",
        "echo public >/var/lib/files/.zfs-notes",
        "echo public >/var/lib/files/..-litestream",
        "systemctl start nginx",
    )
    machine.wait_for_open_port(56671)

    with subtest("files site"):
        url = "http://localhost:56671"
        assert machine.succeed(f"curl -sf {url}/tmp/report") == "public\n"
        machine.succeed(f"curl -sf {url}/.zfs-notes")
        # The proxy's visitors cannot reach this port.
        headers = machine.succeed(f"curl -sI {url}/tmp").lower()
        assert "\nlocation: /tmp/\r" in headers, headers
        machine.succeed("zfs snapshot rpool/data/files@public")
        machine.succeed("test -e /var/lib/files/.zfs/snapshot/public/tmp/report")
        for path in ["/.zfs", "/.zfs/", "/.zfs/snapshot/", "/.zfs/snapshot/public/tmp/report"]:
            code = machine.succeed(f"curl -s -o /dev/null -w '%{{http_code}}' {url}{path}")
            assert code == "404", f"{path}: {code}"
        machine.succeed("zfs destroy rpool/data/files@public")

    with subtest("no snapshot"):
        machine.fail("systemctl start restic-backups-tjoda")

    with subtest("snapshot without the required file"):
        machine.succeed(
            "mkdir /var/lib/app/.app.db-litestream",
            "touch /var/lib/app/app.db",
            "zfs snapshot rpool/data/app@incomplete",
            "zfs snapshot rpool/data/files@complete",
        )
        machine.fail("systemctl start restic-backups-tjoda")
        machine.fail("mountpoint /run/backup/tjoda/app")
        # The complete one is saved, whole, and without a trace of the other.
        machine.succeed("restic-tjoda restore latest --target /tmp/partial")
        assert machine.succeed("cat /tmp/partial/run/backup/tjoda/files/tmp/report") == "public\n"
        machine.succeed("test -e /tmp/partial/run/backup/tjoda/files/..-litestream")
        machine.fail("test -e /tmp/partial/run/backup/tjoda/app")
        machine.succeed(
            "zfs destroy rpool/data/app@incomplete",
            "zfs destroy rpool/data/files@complete",
        )

    with subtest("backs up what sanoid snapshotted"):
        machine.succeed(
            "echo before >/var/lib/app/app.db",
            "systemctl start sanoid",
        )
        # Type=simple: started is not done.
        for app in ["app", "files"]:
            machine.wait_until_succeeds(f"zfs list -t snapshot rpool/data/{app} | grep autosnap")
        machine.succeed(
            "echo after >/var/lib/app/app.db",
            "systemctl start restic-backups-tjoda",
            "restic-tjoda restore latest --target /tmp/restore",
        )
        restored = "/tmp/restore/run/backup/tjoda/app"
        assert machine.succeed(f"cat {restored}/app.db") == "before\n"
        machine.fail(f"test -e {restored}/.app.db-litestream")
        machine.fail("mountpoint /run/backup/tjoda/app")

    with subtest("next run finds its parent"):
        machine.succeed("systemctl start restic-backups-tjoda")
        machine.succeed("restic-tjoda snapshots --json | grep -q '\"parent\"'")

    with subtest("restore of an app the newest backup lacks"):
        machine.succeed(
            "truncate -s 0 /var/lib/app/app.db",
            "zfs snapshot rpool/data/app@broken",
        )
        machine.fail("systemctl start restic-backups-tjoda")
        machine.succeed(
            "restic-tjoda restore latest --path /run/backup/tjoda/app"
            " --include /run/backup/tjoda/app --target /tmp/older"
        )
        assert machine.succeed("cat /tmp/older/run/backup/tjoda/app/app.db") == "before\n"

    with subtest("stale snapshot"):
        machine.succeed(
            "zfs destroy rpool/data/app@broken",
            "systemctl start restic-backups-tjoda",
            "date -s '+4 hours'",
        )
        machine.fail("systemctl start restic-backups-tjoda")
        machine.succeed(
            "journalctl -u restic-backups-tjoda | grep 'rpool/data/app: no snapshot from the last 3 hours: .*@autosnap'"
        )
  '';
}

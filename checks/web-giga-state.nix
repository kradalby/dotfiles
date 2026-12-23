# web.giga backs up a sanoid snapshot, not the live dataset. Runs the
# production module against a local repository: what restic holds must be what
# the snapshot held, and a missing, stale or incomplete snapshot must fail the job.
{ pkgs, ... }:
pkgs.testers.runNixOSTest {
  name = "web-giga-state";

  nodes.machine =
    { lib, ... }:
    {
      imports = [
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

    with subtest("no snapshot"):
        machine.fail("systemctl start restic-backups-tjoda")

    with subtest("snapshot without the required file"):
        machine.succeed(
            "mkdir /var/lib/app/.app.db-litestream",
            "touch /var/lib/app/app.db",
            "zfs snapshot rpool/data/app@incomplete",
        )
        machine.fail("systemctl start restic-backups-tjoda")
        machine.fail("mountpoint /run/backup/tjoda/app")
        machine.succeed("zfs destroy rpool/data/app@incomplete")

    with subtest("backs up what sanoid snapshotted"):
        machine.succeed(
            "echo before >/var/lib/app/app.db",
            "systemctl start sanoid",
        )
        # Type=simple: started is not done.
        machine.wait_until_succeeds("zfs list -t snapshot rpool/data/app | grep autosnap")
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

    with subtest("stale snapshot"):
        machine.succeed("date -s '+4 hours'")
        machine.fail("systemctl start restic-backups-tjoda")
  '';
}

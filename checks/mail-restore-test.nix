# mail.giga's restore test against a local repository. It must pass on a good
# backup, fail on a stale, changed or missing one and without space, and never
# leave its copy of the mail behind.
{ pkgs, inputs }:
pkgs.testers.runNixOSTest {
  name = "mail-restore-test";
  node.specialArgs = { inherit inputs; };

  nodes.machine =
    { lib, ... }:
    {
      imports = [
        ../common/node-exporter.nix
        ../machines/mail.giga/restic.nix
        ../machines/mail.giga/restore-test.nix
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
        virtualisation.emptyDiskImages = [ 4096 ];
        boot.supportedFilesystems = [ "zfs" ];
        networking.hostId = "8e7a1c00";
        # The test sets the clock.
        services.timesyncd.enable = false;

        services.restic.jobs = lib.genAttrs [ "tjoda" "ldn" ] (site: {
          # The host names servers that the test does not have.
          repository = lib.mkForce "/srv/${site}";
          initialize = true;
        });
        # Only by hand, or setting the clock starts them.
        systemd.timers =
          lib.genAttrs
            (lib.concatMap
              (site: [
                "restic-backups-${site}"
                "restic-check-${site}"
                "restic-prune-${site}"
                "stalwart-restore-test-${site}"
              ])
              [
                "jotta"
                "ldn"
                "tjoda"
              ]
            )
            (_: {
              enable = false;
            });
      };
    };

  testScript = ''
    machine.wait_for_unit("multi-user.target")
    textfiles = "/var/lib/prometheus-node-exporter-textfile"
    stamp = f"{textfiles}/stalwart_restore_test_last_success_seconds"

    def clean():
        """Nothing of the scratch copy is left, and the live store is as it was."""
        machine.fail("zfs list -Ho name | grep restore-test")
        machine.fail("mount | grep restore-test")
        assert machine.succeed("cat /var/lib/stalwart/db/CURRENT") == "live\n"

    def logged(site, what):
        """Journald lags behind while the clock jumps."""
        machine.wait_until_succeeds(f"journalctl -u stalwart-restore-test-{site} -n 30 | grep '{what}'", timeout=30)

    def refuses(site, why):
        machine.succeed(f"rm -f {stamp}-{site}.prom")
        machine.fail(f"systemctl start stalwart-restore-test-{site}")
        logged(site, why)
        machine.fail(f"test -e {stamp}-{site}.prom")
        clean()

    machine.succeed(
        "date -s '2027-02-06 10:05 UTC'",
        "zpool create -O mountpoint=none rpool /dev/vdb",
        "zfs create -o canmount=off -o mountpoint=none rpool/data",
        "zfs create -o mountpoint=/var/lib/stalwart rpool/data/stalwart",
        "mkdir /var/lib/stalwart/db",
        "echo saved >/var/lib/stalwart/db/CURRENT",
        "head -c 20M /dev/urandom >/var/lib/stalwart/db/000001.sst",
        "zfs snapshot rpool/data/stalwart@autosnap_1",
        "echo live >/var/lib/stalwart/db/CURRENT",
        "date -s '2027-02-06 10:10 UTC'",
        "systemctl start restic-backups-tjoda restic-backups-ldn",
        # Newer than the backup, so not its source.
        "date -s '2027-02-06 10:12 UTC'",
        "zfs snapshot rpool/data/stalwart@autosnap_2",
    )

    with subtest("outside its window it does nothing"):
        for now in ("10:14", "10:30", "03:20"):
            machine.succeed(f"date -s '2027-02-06 {now} UTC'", "systemctl start stalwart-restore-test-tjoda")
            machine.fail(f"test -e {stamp}-tjoda.prom")

    with subtest("never beside a backup"):
        machine.succeed(
            "date -s '2027-02-06 10:20 UTC'",
            "systemd-run --no-block --unit=restic-backups-long.service -p Type=oneshot sleep infinity",
            "systemctl start stalwart-restore-test-tjoda",
        )
        logged("tjoda", "restic is running")
        machine.succeed("systemctl kill --signal=KILL restic-backups-long")
        machine.fail(f"test -e {stamp}-tjoda.prom")

    with subtest("a good backup of each site passes"):
        machine.succeed(
            "date -s '2027-02-06 10:20 UTC'",
            "systemctl start stalwart-restore-test-tjoda stalwart-restore-test-ldn",
        )
        logged("tjoda", "equals rpool/data/stalwart@autosnap_1")
        clean()
        metrics = machine.succeed("curl -sf localhost:9100/metrics")
        for site in ("tjoda", "ldn"):
            assert f'stalwart_restore_test_last_success_seconds{{repo="{site}"}}' in metrics, metrics
            assert f'stalwart_restore_test_space_short{{repo="{site}"}} 0' in metrics, metrics
        assert "\nnode_textfile_scrape_error 0\n" in metrics, metrics

    with subtest("a copy left by a power cut is removed"):
        machine.succeed("zfs create rpool/data/restore-test-tjoda", "date -s '2027-02-06 10:20 UTC'")
        machine.succeed("systemctl start stalwart-restore-test-tjoda")
        clean()

    with subtest("a backup that differs from its source"):
        machine.succeed(
            "date -s '2027-02-06 10:20 UTC'",
            "mkdir -p /run/backup/ldn/stalwart",
            "cp -r /var/lib/stalwart/.zfs/snapshot/autosnap_2/db /run/backup/ldn/stalwart",
            # A few bytes in a file of the same size and name.
            "printf xxxxxxxx | dd of=/run/backup/ldn/stalwart/db/000001.sst bs=1 seek=1000000 conv=notrunc",
            "restic-ldn backup /run/backup/ldn/stalwart",
        )
        refuses("ldn", "000001.sst.* differ")

    with subtest("a damaged repository"):
        machine.succeed(
            "find /srv/tjoda/data -type f -size +1M -exec dd if=/dev/zero of={} bs=100k count=1 seek=2 conv=notrunc ';'"
        )
        refuses("tjoda", "Fatal")

    with subtest("not enough space"):
        machine.succeed("zfs create -o refreservation=3G rpool/filler")
        refuses("ldn", "not enough free space")
        machine.succeed(f"grep -q '\"ldn\"}} 1$' {textfiles}/stalwart_restore_test_space_short-ldn.prom")
        machine.succeed("zfs destroy rpool/filler")

    with subtest("a stale backup"):
        machine.succeed("date -s '2027-02-06 14:20 UTC'")
        refuses("ldn", "over 3 hours old")
  '';
}

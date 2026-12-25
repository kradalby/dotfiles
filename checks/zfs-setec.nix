# A dataset unlocked by setec, with the production modules around it. The key
# server is a stand-in, the client is the real one. Not covered: the grant, and
# a root pool, which the initrd imports.
{ pkgs, ... }:
let
  inherit (pkgs) lib;
  keys = map (word: lib.concatStrings (lib.genList (_: word) 8)) [
    "5e7ec0de"
    "0ddba115"
  ];

  mkTest =
    name: script:
    pkgs.testers.runNixOSTest {
      inherit name;
      globalTimeout = 600;

      nodes.keys = {
        networking.firewall.allowedTCPPorts = [ 80 ];
        systemd.services.setec = {
          wantedBy = [ "multi-user.target" ];
          serviceConfig.ExecStart = import ./setec-stand-in.nix {
            inherit pkgs keys;
            name = "app/test/zfs-key";
          };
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
            # Else the first boot looks a minute for the pool.
            systemd.services.zfs-import-rpool.unitConfig.ConditionPathExists = "/var/lib/pool-exists";
            # Not logged in; here for its place in the boot order.
            services.tailscale.enable = true;
            services.openssh.enable = true;
            environment.systemPackages = [ pkgs.setec ];
            environment.variables.SETEC_SERVER = "http://keys";

            services.zfs-setec."rpool/data/app" = "app/test/zfs-key";
            systemd.services.zfs-key-rpool-data-app = {
              environment.SETEC_SERVER = "http://keys";
              # Only shorter, to see several tries.
              serviceConfig = {
                RestartSec = lib.mkForce 3;
                TimeoutStartSec = lib.mkForce 10;
              };
            };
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

        def files(path):
            return machine.succeed(f"cd {path} && find . -type f -exec sha256sum {{}} + | sort")

        def up():
            machine.wait_for_unit("app.service", timeout=120)
            assert machine.succeed("findmnt -no SOURCE /var/lib/app").strip() == "rpool/data/app"

        def locked(reason):
            """A new try fails for this reason; the service is down and wrote nothing to root."""
            now = machine.succeed("sleep 1; date +%s").strip()
            machine.wait_until_succeeds(f"journalctl -u {KEY} --since=@{now} | grep -q '{reason}'", timeout=60)
            assert state("app") == "inactive", state("app")
            assert state(KEY) in ("activating", "deactivating"), state(KEY)
            machine.fail("mountpoint /var/lib/app")
            machine.succeed('test -z "$(find /var/lib/app -type f)"')

        def boot():
            machine.start()
            machine.wait_for_unit("sshd.service", timeout=120)
            machine.wait_for_unit("tailscaled.service", timeout=120)

        start_all()
        keys.wait_for_open_port(80)
        machine.succeed(
            "mkdir -p /var/lib/app",
            "touch /var/lib/pool-exists",
            "zpool create -O mountpoint=none -O compression=zstd rpool /dev/vdb",
            "zfs create -o canmount=off -o mountpoint=none rpool/data",
        )
      ''
      + script;
    };
in
{
  unlock = mkTest "zfs-setec-unlock" ''
    machine.succeed(
        "setec get app/test/zfs-key | zfs create -u -o encryption=aes-256-gcm -o keyformat=hex"
        " -o keylocation=prompt -o canmount=noauto -o mountpoint=/var/lib/app rpool/data/app",
        "systemctl start app",
    )
    up()
    store = files("/var/lib/app")

    with subtest("every reboot unlocks without a person, a power cut too"):
        for cut in (False, False, True):
            machine.succeed("sync")
            if cut:
                machine.crash()
            else:
                machine.shutdown()
            boot()
            up()
            assert files("/var/lib/app") == store

    with subtest("no file has the key"):
        code, out = machine.execute("grep -rlsF ${lib.head keys} /var /run /etc /root /tmp")
        assert code in (1, 2) and not out, out

    with subtest("losing setec does not touch a running service"):
        keys.succeed("echo deny >/run/setec-mode")
        machine.fail("setec get app/test/zfs-key")
        # Longer than a retry and a timeout of the key unit.
        machine.sleep(15)
        for unit in ("app", KEY):
            assert state(unit) == "active", state(unit)

    with subtest("no access at boot: locked, the rest of the host is up"):
        machine.shutdown()
        boot()
        locked("access denied")
        machine.succeed("systemctl start sanoid")
        machine.wait_until_succeeds("zfs list -t snapshot rpool/data/app | grep autosnap")

    with subtest("a backup waits instead of failing"):
        machine.succeed("systemctl start --no-block restic-backups-local")
        machine.succeed("systemctl list-jobs | grep restic-backups-local")
        assert state("restic-backups-local") == "inactive"

    with subtest("wrong key, hanging server, no server: still locked"):
        keys.succeed("echo wrong >/run/setec-mode")
        locked("Key load error")
        keys.succeed("echo hang >/run/setec-mode")
        locked("timed out")
        keys.succeed("systemctl stop setec")
        locked("connection refused")
        assert state("restic-backups-local") == "inactive"
        assert not machine.succeed("systemctl list-units --failed --no-legend").strip()

    with subtest("access back: service and backup go on by themselves"):
        keys.succeed("rm /run/setec-mode", "systemctl start setec")
        up()
        assert files("/var/lib/app") == store
        machine.wait_until_succeeds("restic-local snapshots --json | grep -q /run/backup/local/app", timeout=60)
        machine.wait_for_unit("multi-user.target", timeout=60)
  '';

  # Plain to encrypted, as machines/mail.giga/README.md does it.
  move = mkTest "zfs-setec-move" ''
    def backup(snapshot):
        """Back up the given new snapshot; restic's summary of it."""
        machine.succeed(
            f"zfs snapshot rpool/data/app@{snapshot}",
            "systemctl start restic-backups-local",
        )
        return machine.succeed("journalctl -u restic-backups-local -o cat | grep '^Files:' | tail -1")

    with subtest("a plain dataset is refused, on a cold boot too"):
        machine.succeed("zfs create -u -o canmount=noauto -o mountpoint=/var/lib/app rpool/data/app")
        machine.succeed("systemctl start --no-block app")
        locked("no key of its own")
        machine.shutdown()
        boot()
        locked("no key of its own")

    with subtest("the move keeps files, snapshots and restic's parent"):
        # The mount wants the key; take the unit out of the way for the plain store.
        machine.succeed(
            f"systemctl stop app var-lib-app.mount {KEY}",
            "mount -t zfs -o zfsutil rpool/data/app /var/lib/app",
            "echo plain >/var/lib/app/store",
            # Small enough for embedded blocks, which encryption does not have.
            "for i in $(seq 200); do echo tiny $i >/var/lib/app/tiny-$i; done",
            "head -c 50M /dev/urandom >/var/lib/app/big",
        )
        first = files("/var/lib/app")
        print(backup("one"))
        # The bulk goes while the service still runs, the rest while it is down.
        machine.succeed(
            "set -o pipefail; umask 077; setec get app/test/zfs-key >/run/key",
            "set -o pipefail; zfs send -R rpool/data/app@one | zfs receive -u -o encryption=aes-256-gcm"
            " -o keyformat=hex -o keylocation=file:///run/key rpool/data/app-new",
            "echo late >/var/lib/app/late",
        )
        last = files("/var/lib/app")
        machine.succeed(
            "umount /var/lib/app",
            "zfs snapshot rpool/data/app@two",
            "set -o pipefail; zfs send -R -I @one rpool/data/app@two | zfs receive -u rpool/data/app-new",
            "zfs set keylocation=prompt rpool/data/app-new",
            "rm /run/key",
            "set -o pipefail; setec get app/test/zfs-key | zfs load-key -n -L prompt rpool/data/app-new",
            "zfs rename -u rpool/data/app rpool/data/app-plain",
            "zfs rename -u rpool/data/app-new rpool/data/app",
            "systemctl start app",
        )
        up()
        assert machine.succeed("zfs get -Ho value encryption,canmount rpool/data/app").split() == ["aes-256-gcm", "noauto"]
        assert files("/var/lib/app") == last
        machine.succeed("mkdir /mnt; mount -t zfs rpool/data/app@one /mnt")
        assert files("/mnt") == first
        machine.succeed("umount /mnt")
        summary = backup("three")
        print(summary)
        assert "1 new," in summary and "0 changed," in summary and "202 unmodified" in summary, summary

    with subtest("a cold boot takes the encrypted one"):
        machine.shutdown()
        boot()
        up()
        assert files("/var/lib/app") == last

    with subtest("restore from restic"):
        machine.succeed("restic-local restore latest --target /tmp/restore")
        assert files("/tmp/restore/run/backup/local/app") == last

    with subtest("back to plain, with what was written since"):
        machine.succeed(
            "echo newer >/var/lib/app/newer",
            f"systemctl stop app var-lib-app.mount {KEY}",
            "zfs snapshot rpool/data/app@back",
            "set -o pipefail; zfs send rpool/data/app@back | zfs receive -u -o canmount=noauto rpool/data/app-back",
            "mount -t zfs -o zfsutil rpool/data/app-back /mnt",
        )
        assert machine.succeed("zfs get -Ho value encryption rpool/data/app-back").strip() == "off"
        assert machine.succeed("cat /mnt/newer") == "newer\n"
  '';
}

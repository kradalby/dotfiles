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
        # Nothing listens on 25: refused if a packet gets here.
        networking.firewall.allowedTCPPorts = [
          25
          80
        ];
        environment.systemPackages = [ pkgs.curl ];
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
              requiredBy = [ "app.service" ];
              before = [ "app.service" ];
              environment.SETEC_SERVER = "http://keys";
              # Only shorter, to see several tries.
              serviceConfig = {
                RestartSec = lib.mkForce 3;
                TimeoutStartSec = lib.mkForce 10;
              };
            };
            systemd.services.zfs-key-check-rpool-data-app.environment.SETEC_SERVER = "http://keys";
            virtualisation.fileSystems."/var/lib/app" = {
              device = "rpool/data/app";
              fsType = "zfs";
              options = [
                "zfsutil"
                "nofail"
              ];
            };

            # The move starts plain, before a deploy with the entry above.
            specialisation.plain.configuration = {
              services.zfs-setec = lib.mkForce { };
              boot.zfs.requestEncryptionCredentials = [ ];
              # Else the settings above leave a unit without a command.
              systemd.services.zfs-key-rpool-data-app = {
                enable = false;
                requiredBy = lib.mkForce [ ];
              };
              systemd.services.zfs-key-check-rpool-data-app.enable = false;
            };
            specialisation.changed.configuration.systemd.services.zfs-key-rpool-data-app.environment.CHANGED =
              "1";
            system.switch.enable = true;
            networking.nftables.enable = true;
            networking.firewall.allowedTCPPorts = [ 993 ];

            # Answers on a mail port, for the firewall of the move.
            systemd.services.app = {
              wantedBy = [ "multi-user.target" ];
              serviceConfig = {
                StateDirectory = "app";
                ExecStart = pkgs.writeShellScript "app" ''
                  [ -e /var/lib/app/store ] || date +%s%N >/var/lib/app/store
                  exec ${lib.getExe pkgs.python3} -m http.server 993 -d /var/empty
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
            systemd.timers =
              lib.genAttrs [ "sanoid" "restic-backups-local" "zfs-key-check-rpool-data-app" ]
                (_: {
                  wantedBy = lib.mkForce [ ];
                  timerConfig.OnCalendar = lib.mkForce "yearly";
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

    with subtest("the daily check: a wrong key fails the unit, the right one passes"):
        check = "zfs-key-check-rpool-data-app"
        keys.succeed("echo wrong >/run/setec-mode")
        machine.fail(f"systemctl start {check}")
        assert state(check) == "failed", state(check)
        assert state("app") == "active", state("app")
        keys.succeed("rm /run/setec-mode")
        machine.succeed(f"systemctl start {check}")
        assert state(check) == "inactive", state(check)

    with subtest("no file has the key"):
        def searched(_):
            code, out = machine.execute("grep -rlF ${lib.head keys} /var /run /etc /root /tmp")
            assert not out, out
            # 2 is an error, not "no match": a file went away meanwhile. Search again.
            return code == 1

        retry(searched, timeout_seconds=60)

    with subtest("losing setec does not touch a running service"):
        keys.succeed("echo deny >/run/setec-mode")
        machine.fail("setec get app/test/zfs-key")
        pid = machine.succeed("systemctl show -P MainPID app")
        # A deploy, with the key unit changed so that it has a reason to run.
        machine.succeed("/run/current-system/specialisation/changed/bin/switch-to-configuration test")
        for unit in ("app", KEY):
            assert state(unit) == "active", state(unit)
        assert machine.succeed("systemctl show -P MainPID app") == pid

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

  # The script of the live move, from plain to encrypted and then to a new key.
  move = mkTest "zfs-setec-move" ''
    ENV = (
        "DS=rpool/data/app SECRET=app/test/zfs-key SETEC_SERVER=http://keys UNITS=app.service"
        " JOBS='sanoid restic-backups-local' PORTS=993 bash ${../machines/mail.giga/move-store.sh} "
    )

    def move(step):
        print(machine.succeed(ENV + step + " 2>&1"))

    def refused(step, reason):
        out = machine.fail(ENV + step + " 2>&1")
        assert reason in out, out

    def public():
        machine.wait_for_open_port(993)
        keys.succeed("curl -sf -m 5 -o /dev/null http://machine:993")
        # 7 is refused, by the far end.
        assert machine.execute("curl -s -m 5 telnet://keys:25")[0] == 7
        for timer in ("sanoid.timer", "restic-backups-local.timer"):
            assert state(timer) == "active", timer

    def closed():
        machine.wait_for_open_port(993)
        machine.succeed("curl -sf -m 5 -o /dev/null http://localhost:993")
        assert keys.execute("curl -s -m 5 http://machine:993")[0] == 28
        assert machine.execute("curl -s -m 5 telnet://keys:25")[0] == 28

    def encryption():
        return machine.succeed("zfs get -Ho value encryption rpool/data/app").strip()

    def write(name):
        machine.succeed(f"echo {name} >/var/lib/app/{name}")
        return files("/var/lib/app")

    def backup(snapshot):
        """Back up the given new snapshot; restic's summary of it."""
        machine.succeed(
            f"zfs snapshot rpool/data/app@{snapshot}",
            "systemctl start restic-backups-local",
        )
        return machine.succeed("journalctl -u restic-backups-local -o cat | grep '^Files:' | tail -1")

    def reboot(cut=False):
        machine.succeed("sync")
        if cut:
            machine.crash()
        else:
            machine.shutdown()
        boot()

    def snapshot_one():
        machine.succeed("mkdir -p /mnt; mount -t zfs rpool/data/app@one /mnt")
        found = files("/mnt")
        machine.succeed("umount /mnt")
        return found

    DROP_COPY = "zfs destroy -r rpool/data/app-new"

    with subtest("a plain dataset is refused, on a cold boot too"):
        machine.succeed("zfs create -u -o canmount=noauto -o mountpoint=/var/lib/app rpool/data/app")
        machine.succeed("systemctl start --no-block app")
        locked("no key of its own")
        reboot()
        locked("no key of its own")

    with subtest("a plain dataset that ZFS mounts by itself: the service does not write to it"):
        machine.succeed("zfs set canmount=on rpool/data/app")
        reboot()
        machine.wait_until_succeeds(f"journalctl -b -u {KEY} | grep -q 'no key of its own'", timeout=60)
        assert machine.succeed("findmnt -no SOURCE /var/lib/app").strip() == "rpool/data/app"
        assert state("app") == "inactive", state("app")
        machine.succeed('test -z "$(find /var/lib/app -type f)"')
        machine.succeed("zfs set canmount=noauto rpool/data/app")

    with subtest("before the move: plain, without the module"):
        machine.succeed(
            "/run/current-system/specialisation/plain/bin/switch-to-configuration test",
            "systemctl start app sanoid.timer restic-backups-local.timer",
            # Small enough for embedded blocks, which encryption does not have.
            "for i in $(seq 200); do echo tiny $i >/var/lib/app/tiny-$i; done",
            "head -c 50M /dev/urandom >/var/lib/app/big",
        )
        up()
        public()
        first = files("/var/lib/app")
        backup("one")

    with subtest("no key, no copy"):
        keys.succeed("echo deny >/run/setec-mode")
        refused("copy", "FAILED")
        machine.fail("zfs list rpool/data/app-new")
        keys.succeed("rm /run/setec-mode")
        public()

    with subtest("swap is closed both ways, undo goes back"):
        move("copy")
        refused("copy", "half done")
        late = write("late")
        move("swap")
        up()
        closed()
        assert (encryption(), files("/var/lib/app")) == ("aes-256-gcm", late)
        write("trial")
        move("undo")
        up()
        public()
        assert (encryption(), files("/var/lib/app")) == ("off", late)
        machine.succeed(DROP_COPY)

    with subtest("files left below the mount: swap stops, undo still works"):
        move("copy")
        machine.succeed(
            "systemctl stop app var-lib-app.mount",
            "touch /var/lib/app/stray",
            "systemctl start app",
        )
        refused("swap", "files on the root filesystem")
        move("undo")
        up()
        public()
        machine.succeed(
            "systemctl stop app var-lib-app.mount",
            "rm /var/lib/app/stray",
            "systemctl start app",
            DROP_COPY,
        )

    with subtest("a child dataset: refused with mail up"):
        child = "zfs create -u -o canmount=off rpool/data/app/child"
        machine.succeed(child)
        refused("copy", "has child datasets")
        machine.succeed("zfs destroy rpool/data/app/child")
        move("copy")
        machine.succeed(child)
        refused("swap", "has child datasets")
        machine.succeed("zfs destroy rpool/data/app/child", DROP_COPY)
        public()

    with subtest("a job that does not exist: refused with mail up"):
        move("copy")
        out = machine.fail(ENV.replace("JOBS='sanoid", "JOBS='nosuch") + "swap 2>&1")
        assert "mail goes down" not in out, out
        public()

    with subtest("the store is busy: swap stops, undo still works"):
        # Not --working-directory: systemd would stop it with the mount.
        machine.succeed("systemd-run --unit=busy $(type -P bash) -c 'cd /var/lib/app && exec ${pkgs.coreutils}/bin/sleep 1000'")
        machine.wait_until_succeeds("readlink /proc/$(systemctl show -P MainPID busy)/cwd | grep -x /var/lib/app", timeout=10)
        refused("swap", "FAILED")
        assert state("app") == "inactive"
        move("undo")
        up()
        public()
        machine.succeed("systemctl stop busy", DROP_COPY)

    with subtest("a second step is refused and leaves the first one's key"):
        machine.succeed("touch /run/move-store.key; systemd-run --unit=first $(type -P flock) /run/move-store.lock $(type -P sleep) 1000")
        machine.wait_until_fails("flock -n /run/move-store.lock true", timeout=10)
        refused("copy", "another step still runs")
        machine.succeed("rm /run/move-store.key", "systemctl stop first")

    with subtest("the move, with the connection lost during swap"):
        move("copy")
        machine.succeed(f"rm -f /run/rc; ({ENV} swap; echo $? >/run/rc) 2>&1 | true; grep -qx 0 /run/rc")
        up()
        closed()
        with subtest("a failing firewall is not reported as open"):
            machine.succeed("mkdir /run/bad; printf '#!/bin/sh\nexit 1\n' >/run/bad/nft; chmod +x /run/bad/nft")
            machine.fail("PATH=/run/bad:$PATH " + ENV + "open")
        closed()
        move("open")
        public()
        refused("undo", "may have new mail")
        assert (encryption(), files("/var/lib/app")) == ("aes-256-gcm", late)
        assert snapshot_one() == first
        summary = backup("two")
        assert "1 new," in summary and "0 changed," in summary and "202 unmodified" in summary, summary

    with subtest("the deploy with the entry does not restart the service"):
        pid = machine.succeed("systemctl show -P MainPID app")
        machine.succeed("$(readlink -f /run/booted-system)/bin/switch-to-configuration test")
        assert state(KEY) == "active"
        assert machine.succeed("systemctl show -P MainPID app") == pid
        reboot()
        up()
        assert files("/var/lib/app") == late

    with subtest("restore from restic"):
        machine.succeed("restic-local restore latest --target /tmp/restore")
        assert files("/tmp/restore/run/backup/local/app") == late

    with subtest("new key: a reboot after copy keeps the old store up"):
        machine.succeed("zfs destroy -r rpool/data/app-old")
        refused("copy 3", "FAILED")
        move("copy 2")
        reboot()
        up()
        refused("swap 2", "rebooted since copy")
        machine.succeed(DROP_COPY)

    with subtest("new key: undo goes back to the old key"):
        move("copy 2")
        move("swap 2")
        closed()
        move("undo")
        up()
        public()
        machine.succeed(DROP_COPY)
        assert files("/var/lib/app") == late

    with subtest("new key: power cut between the renames, undo goes back"):
        move("copy 2")
        machine.succeed(
            "systemctl stop app var-lib-app.mount",
            "zfs set readonly=on rpool/data/app",
            "zfs rename -u rpool/data/app rpool/data/app-old",
        )
        reboot(cut=True)
        refused("open", "not swapped")
        move("undo")
        up()
        public()
        machine.succeed(DROP_COPY)
        assert files("/var/lib/app") == late

    with subtest("new key: reboot after swap goes forward only"):
        move("copy 2")
        last = write("last")
        move("swap 2")
        reboot()
        locked("Key load error")
        refused("undo", "may have new mail")
        refused("open", "activate its version first")
        keys.succeed("echo 2 >/run/setec-active")
        move("open")
        up()
        public()
        reboot()
        up()
        assert files("/var/lib/app") == last
        assert snapshot_one() == first

    with subtest("back to plain: the system without the module, then the store"):
        machine.succeed("/run/current-system/specialisation/plain/bin/switch-to-configuration test")
        assert encryption() == "aes-256-gcm"
        machine.succeed(
            "systemctl stop app var-lib-app.mount",
            "zfs snapshot rpool/data/app@plain",
            "set -o pipefail; zfs send rpool/data/app@plain |"
            " zfs receive -u -o canmount=noauto -o mountpoint=/var/lib/app rpool/data/app-plain",
            "zfs rename -u rpool/data/app rpool/data/app-encrypted",
            "zfs rename -u rpool/data/app-plain rpool/data/app",
            "systemctl start app",
        )
        up()
        assert (encryption(), files("/var/lib/app")) == ("off", last)
  '';
}

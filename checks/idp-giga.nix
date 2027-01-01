# tsidp on idp.giga with state from another host: it must refuse to start
# without it, and own it when it is there, whatever user it came from. The
# dataset is a real one, because DynamicUser treats a mount its own way.
{ pkgs, inputs, ... }:
pkgs.testers.runNixOSTest {
  name = "idp-giga";

  node.specialArgs = { inherit inputs; };

  nodes.machine =
    { lib, ... }:
    {
      imports = [
        inputs.tsidp.nixosModules.default
        ../machines/idp.giga/tsidp.nix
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
        virtualisation.emptyDiskImages = [ 1024 ];
        boot.supportedFilesystems = [ "zfs" ];
        networking.hostId = "8e7a1c00";

        services.tsidp.enable = lib.mkForce true;
        # The qemu-vm module drops fileSystems of the host.
        virtualisation.fileSystems."/var/lib/private/tsidp" = {
          device = "rpool/data/tsidp";
          fsType = "zfs";
          options = [
            "zfsutil"
            "nofail"
            "noauto"
          ];
        };

        services.restic.jobs.jotta = {
          repository = lib.mkForce "/srv/repo";
          serverPrune = lib.mkForce false;
          initialize = true;
        };
        # Only by hand, so the test decides which snapshot exists.
        systemd.timers =
          lib.genAttrs
            [
              "sanoid"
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
    state = "/var/lib/private/tsidp"
    machine.wait_for_unit("multi-user.target")
    machine.succeed(
        "zpool create -O mountpoint=none rpool /dev/vdb",
        "zfs create rpool/data",
        f"zfs create -o mountpoint={state} rpool/data/tsidp",
        f"mountpoint {state}",
    )

    with subtest("no state, no start"):
        machine.execute("systemctl stop tsidp; systemctl reset-failed tsidp")
        machine.fail("systemctl start tsidp")
        machine.succeed(f"test -z \"$(ls -A {state})\"")

    with subtest("takes over the state of another host"):
        # An empty store is a valid one: a node that has not joined.
        machine.succeed(
            f"echo '{{}}' >{state}/tailscaled.state",
            f"echo 'not a key' >{state}/oidc-key.json",
            f"chmod 0600 {state}/*.*",
            f"chown -R 65266:65266 {state}",
            "systemctl start tsidp",
        )
        # It writes its own files there, and has read the old ones.
        machine.wait_until_succeeds(f"test -s {state}/tailscaled.log.conf", timeout=60)
        machine.wait_until_succeeds(f"grep -q _machinekey {state}/tailscaled.state", timeout=60)
        machine.succeed("systemctl is-active tsidp")
        assert machine.succeed("stat -c %a /var/lib/private") == "700\n"

    with subtest("the backup holds it"):
        machine.succeed("systemctl start sanoid")
        machine.wait_until_succeeds("zfs list -t snapshot rpool/data/tsidp | grep autosnap")
        machine.succeed(
            "systemctl start restic-backups-jotta",
            # The restore in machines/idp.giga/README.md.
            "restic-jotta restore latest:/run/backup/jotta/tsidp --target /tmp/restore",
            "grep -q 'not a key' /tmp/restore/oidc-key.json",
            "test -s /tmp/restore/tailscaled.state",
        )
  '';
}

# State of the apps on this host: one hand-made dataset each (./README.md),
# snapshotted by sanoid. Restic reads the newest snapshot, never the live
# dataset (../../common/incus-zfs.nix), so a database and its WAL match.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.my.web) stateful;
  sites = [
    "tjoda"
    "ldn"
    "jotta"
  ];

  # Per site, since the jobs overlap. The path is the same every run, or
  # restic would find no parent snapshot and read everything again.
  mountRoot = site: "/run/backup/${site}";

  mountSnapshots =
    site:
    pkgs.writeShellApplication {
      name = "mount-snapshots-${site}";
      runtimeInputs = [
        config.boot.zfs.package
        pkgs.coreutils
        pkgs.util-linux
      ];
      text = ''
        apps=(${lib.escapeShellArgs stateful})
        for app in "''${apps[@]}"; do
          newest=$(zfs list -Hp -t snapshot -o creation,name -s creation -d1 "rpool/data/$app" | tail -1)
          read -r created snapshot <<<"$newest"
          if [ -z "$snapshot" ] || [ $(($(date +%s) - created)) -gt 10800 ]; then
            echo "rpool/data/$app: no snapshot from the last 3 hours: ''${newest:-none}" >&2
            exit 1
          fi
          dir=${mountRoot site}/$app
          mkdir -p "$dir"
          if mountpoint -q "$dir"; then umount "$dir"; fi
          mount -t zfs "$snapshot" "$dir"
          if [ -z "$(ls -A "$dir")" ]; then
            echo "$snapshot is empty" >&2
            exit 1
          fi
        done
      '';
    };

  unmountSnapshots =
    site:
    pkgs.writeShellApplication {
      name = "unmount-snapshots-${site}";
      runtimeInputs = [ pkgs.util-linux ];
      text = ''
        apps=(${lib.escapeShellArgs stateful})
        for app in "''${apps[@]}"; do
          dir=${mountRoot site}/$app
          if mountpoint -q "$dir"; then umount "$dir"; fi
        done
      '';
    };

  mkJob = site: {
    enable = true;
    inherit site;
    secret = "restic-web-giga-token";
    paths = map (app: "${mountRoot site}/${app}") stateful;
    extraConfig.exclude = [ "${mountRoot site}/*/.*-litestream" ];
  };
in
{
  imports = [ ../../common/sanoid-exporter.nix ];

  options.my.web.stateful = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = [ ];
    description = "Apps with state in /var/lib/<app>, on the dataset rpool/data/<app>.";
  };

  config = lib.mkIf (stateful != [ ]) {
    # nofail: boot goes on without one. The app must refuse to start then
    # (AssertPathIsMountPoint), or it begins again with no data.
    fileSystems = lib.listToAttrs (
      map (
        app:
        lib.nameValuePair "/var/lib/${app}" {
          device = "rpool/data/${app}";
          fsType = "zfs";
          options = [
            "zfsutil"
            "nofail"
          ];
        }
      ) stateful
    );

    services.sanoid = {
      enable = true;
      datasets = lib.genAttrs (map (app: "rpool/data/${app}") stateful) (_: {
        hourly = 24;
        daily = 7;
        monthly = 0;
        yearly = 0;
        autosnap = true;
        autoprune = true;
      });
    };

    services.restic.jobs = {
      tjoda = mkJob "tjoda";
      ldn = mkJob "ldn";
      # Opaque repo name on Jotta: nothing host-identifying at the provider.
      jotta = mkJob "jotta" // {
        targetHost = "f1f8b75c3b6ece18356a57852e3feb46";
        # Jotta egress is paid/slow: metadata only, monthly.
        check = {
          args = [ ];
          interval = "monthly";
        };
      };
    };

    systemd.services = lib.listToAttrs (
      map (
        site:
        lib.nameValuePair "restic-backups-${site}" {
          serviceConfig = {
            # Each command gets its own mounts with PrivateTmp, "+" or not: restic
            # would back up the empty mount point and report success. Its TMPDIR
            # is the cache directory anyway.
            PrivateTmp = lib.mkForce false;
            # Before the source guard, which wants every path to exist.
            ExecStartPre = lib.mkBefore [ (lib.getExe (mountSnapshots site)) ];
            ExecStopPost = [ (lib.getExe (unmountSnapshots site)) ];
          };
        }
      ) sites
    );
  };
}

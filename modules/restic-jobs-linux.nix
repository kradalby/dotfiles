{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
with lib;
let
  cfg = config.services.restic.jobs;

  prunes = jobCfg: jobCfg.enable && (jobCfg.pruneOpts != [ ] || jobCfg.serverPrune);

  # https, because the call carries the password of the repository.
  serverPruneCommand =
    jobName:
    let
      backup = config.services.restic.backups.${jobName};
      url = "https://" + removeSuffix "/" (removePrefix "rest:http://" backup.repository);
      tsrestic = inputs.tsrestic.packages.${pkgs.stdenv.hostPlatform.system}.default;
    in
    "${getExe tsrestic} prune --password-file ${backup.passwordFile} ${url}";

  # Fleet identity is <host>-<site> (core-tjoda, dev-ldn) — the same name the
  # tailnet and every scrape target uses. NEVER the bare hostName: `core`,
  # `dev` and `storage` are each shared by two machines, so a bare name merges
  # two hosts into one pushgateway series and a failing host is hidden behind
  # its healthy twin. Hosts without a site (garnix, gigabuilder) keep their
  # plain name, since removeSuffix leaves nothing to dash.
  fleetInstance = builtins.replaceStrings [ "." ] [ "-" ] (
    removeSuffix ".fap.no" config.networking.fqdnOrHostName
  );

  # State directories of DynamicUser units live under /var/lib/private/<x>;
  # /var/lib/<x> is only a symlink and restic snapshots it as ~20 bytes.
  # A backup path that is itself a symlink is essentially always this
  # mistake. Missing entries in restic's files-from list are silently skipped
  # with exit 0, so every declared source must exist before the backup starts.
  sourceGuard =
    jobName: jobCfg:
    let
      # mountSnapshots decides about these.
      snapshotDirs = map (dataset: "/run/backup/${jobName}/${baseNameOf dataset}") (
        attrNames jobCfg.snapshots
      );
    in
    pkgs.writeShellScript "restic-source-guard-${jobName}" ''
      status=0
      for p in ${escapeShellArgs (subtractLists snapshotDirs jobCfg.paths)}; do
        if [ -L "$p" ]; then
          echo "restic job ${jobName}: $p is a symlink ($(readlink "$p")) — back up the target instead (DynamicUser state lives in /var/lib/private/)" >&2
          status=1
        elif [ ! -e "$p" ]; then
          echo "restic job ${jobName}: required source $p does not exist" >&2
          status=1
        fi
      done
      exit $status
    '';

  # Per job, since jobs overlap. The path is the same every run, or restic
  # would find no parent snapshot and read everything again.
  mountSnapshots =
    jobName: snapshots:
    pkgs.writeShellApplication {
      name = "mount-snapshots-${jobName}";
      runtimeInputs = [
        config.boot.zfs.package
        pkgs.coreutils
        pkgs.util-linux
      ];
      text = ''
        # Mounts of one snapshot at the same moment fail as busy.
        mkdir -p /run/backup
        exec 9</run/backup
        flock 9
        incomplete=/run/backup/${jobName}.incomplete
        rm -f "$incomplete"
        usable=0

        # <dataset> <required file>...
        mount_snapshot() {
          local dataset=$1 newest created snapshot file
          shift
          newest=$(zfs list -Hp -t snapshot -o creation,name -s creation -d1 "$dataset" | tail -1) || return 1
          read -r created snapshot <<<"$newest"
          if [ -z "$snapshot" ] || [ $(($(date +%s) - created)) -gt 10800 ]; then
            echo "$dataset: no snapshot from the last 3 hours: ''${newest:-none}" >&2
            return 1
          fi
          mount -t zfs "$snapshot" "$dir" || return 1
          for file; do
            if [ ! -s "$dir/$file" ]; then
              echo "$dataset: $file is missing or empty in the snapshot" >&2
              umount -l "$dir"
              return 1
            fi
          done
        }

        # One bad dataset must not stop the backup of the others, nor may a
        # process still in its mount (umount -l). Its directory goes, so restic
        # leaves it out, and checkSnapshots fails the job.
        backup() {
          dir=/run/backup/${jobName}/''${1##*/}
          mkdir -p "$dir"
          if mountpoint -q "$dir"; then umount -l "$dir"; fi
          if mount_snapshot "$@"; then
            usable=1
          else
            echo "$1" >>"$incomplete"
            rmdir "$dir"
          fi
        }
        ${concatStringsSep "\n" (
          mapAttrsToList (dataset: files: "backup ${escapeShellArgs ([ dataset ] ++ files)}") snapshots
        )}
        [ "$usable" = 1 ]
      '';
    };

  unmountSnapshots =
    jobName: snapshots:
    pkgs.writeShellApplication {
      name = "unmount-snapshots-${jobName}";
      runtimeInputs = [ pkgs.util-linux ];
      text = ''
        # Mounts of one snapshot at the same moment fail as busy.
        mkdir -p /run/backup
        exec 9</run/backup
        flock 9
        dirs=(${
          escapeShellArgs (
            map (dataset: "/run/backup/${jobName}/${baseNameOf dataset}") (attrNames snapshots)
          )
        })
        for dir in "''${dirs[@]}"; do
          if mountpoint -q "$dir"; then umount -l "$dir"; fi
        done
      '';
    };

  checkSnapshots =
    jobName:
    pkgs.writeShellScript "check-snapshots-${jobName}" ''
      if [ -e /run/backup/${jobName}.incomplete ]; then
        echo "restic job ${jobName}: not backed up: $(tr '\n' ' ' </run/backup/${jobName}.incomplete)" >&2
        exit 1
      fi
    '';

  # After every backup unit stops, push the outcome to the pushgateway on
  # core.oracldn. The timer-staleness alerts only prove the timer fired; this
  # is the signal that a backup actually SUCCEEDED recently. Failures are
  # covered by ServiceFailed; this must never flip the unit state itself.
  pushSuccess =
    jobName:
    pkgs.writeShellScript "restic-push-success-${jobName}" ''
      [ "$SERVICE_RESULT" = "success" ] || exit 0
      # Exit 3 counts as success (SuccessExitStatus) but means "some source
      # files could not be read". Push the status alongside the timestamp so
      # ResticBackupPartial can page on a PERSISTENTLY unreadable path, which
      # the success stamp alone would mask forever.
      ${pkgs.curl}/bin/curl -s --max-time 30 --data-binary @- \
        "http://pushgateway/metrics/job/restic/instance/${fleetInstance}/repo/${jobName}" <<EOF || true
      # TYPE restic_backup_last_success_timestamp_seconds gauge
      restic_backup_last_success_timestamp_seconds $(${pkgs.coreutils}/bin/date +%s)
      # TYPE restic_backup_last_exit_status gauge
      restic_backup_last_exit_status ''${EXIT_STATUS:-0}
      EOF
      exit 0
    '';
in
{
  config = {
    systemd.services = mkMerge [
      (mapAttrs' (
        jobName: jobCfg:
        nameValuePair "restic-backups-${jobName}" (
          mkIf jobCfg.enable {
            # A dataset waiting for its key (zfs-setec.nix) holds the job instead of failing it.
            unitConfig.RequiresMountsFor = map (fs: fs.mountPoint) (
              filter (
                fs:
                fs.device != null
                && hasAttr fs.device jobCfg.snapshots
                && hasAttr fs.device (config.services.zfs-setec or { })
              ) (attrValues config.fileSystems)
            );
            # Before the source guard, which wants every path to exist.
            serviceConfig.ExecStartPre =
              optional (jobCfg.snapshots != { }) (getExe (mountSnapshots jobName jobCfg.snapshots))
              ++ [ (sourceGuard jobName jobCfg) ];
            # Fails after the good datasets are saved, so no success is pushed.
            serviceConfig.ExecStartPost = optional (jobCfg.snapshots != { }) (checkSnapshots jobName);
            serviceConfig.ExecStopPost = [
              (pushSuccess jobName)
            ]
            ++ optional (jobCfg.snapshots != { }) (getExe (unmountSnapshots jobName jobCfg.snapshots));
            # With PrivateTmp each command gets its own mounts: restic would back
            # up the empty mount point and report success. TMPDIR is set below.
            serviceConfig.PrivateTmp = mkIf (jobCfg.snapshots != { }) (mkForce false);
            # Exit 3 = "some source files could not be read" (files vanishing
            # mid-scan on live homedirs). A snapshot IS created; treat it as
            # success instead of paging ServiceFailed every time a browser
            # cache file disappears under the scanner. A snapshot has no such excuse.
            serviceConfig.SuccessExitStatus = optional (jobCfg.snapshots == { }) 3;
            # restic streams pack files through $TMPDIR. The default /tmp is a
            # 4G tmpfs here, so unrelated scratch files can starve a backup:
            # every job on dev-ldn died on "no space left on device" writing
            # /tmp/restic-temp-pack-*. CacheDirectory= already gives us a
            # disk-backed per-job dir; point TMPDIR at it so backups only
            # compete with themselves. serviceConfig.Environment (not
            # environment.*): the nixpkgs module copies `environment` into the
            # interactive restic-<job> wrapper, where this root-owned dir would
            # break ad-hoc restores.
            serviceConfig.Environment = [ "TMPDIR=/var/cache/restic-backups-${jobName}" ];
          }
        )
      ) cfg)
      (mapAttrs' (
        jobName: jobCfg:
        nameValuePair "restic-prune-${jobName}" (
          mkIf (prunes jobCfg) {
            description = "restic forget --prune for ${jobName}";
            # Pruning repacks the repo, so it runs weekly here — never as part
            # of the hourly backups (that would mean 24 repacks/day, paid
            # egress on jotta).
            # Prune runs Wednesday, the check Monday, so the two exclusive-lock
            # holders never share a window by construction. The hourly backup
            # is the contended one: on a large repo a run approaches its own
            # interval, so the lock is re-taken almost immediately and the free
            # window is a few minutes somewhere in the day. --retry-lock must
            # span many such windows, and TimeoutStartSec must outlast the
            # wait plus the repack that follows it.
            after = [ "network-online.target" ];
            wants = [ "network-online.target" ];
            environment.TMPDIR = "/var/cache/restic-backups-${jobName}";
            startLimitBurst = mkIf jobCfg.serverPrune 2;
            startLimitIntervalSec = mkIf jobCfg.serverPrune (3 * 24 * 60 * 60);
            serviceConfig = {
              Type = "oneshot";
              CacheDirectory = "restic-backups-${jobName}";
              User = config.services.restic.backups.${jobName}.user;
              # The server gives up after 24h, and its answer says why.
              TimeoutStartSec = if jobCfg.serverPrune then "26h" else "24h";
              # pruneOpts entries are pre-split shell words ("--keep-daily 7");
              # systemd word-splits ExecStart the same way.
              ExecStart =
                if jobCfg.serverPrune then
                  serverPruneCommand jobName
                else
                  "/run/current-system/sw/bin/restic-${jobName} forget --prune --retry-lock=12h ${concatStringsSep " " jobCfg.pruneOpts}";
            }
            // optionalAttrs jobCfg.serverPrune {
              Restart = "on-failure";
              # By then the server removes a lock that a crash left.
              RestartSec = "40min";
            };
          }
        )
      ) cfg)
      (mapAttrs' (
        jobName: jobCfg:
        nameValuePair "restic-check-${jobName}" (
          mkIf (jobCfg.enable && jobCfg.check.enable) {
            description = "restic repository check for ${jobName}";
            # Persistent=true catch-up runs fire seconds after boot; without
            # this ordering they dial before the network is up and page.
            after = [ "network-online.target" ];
            wants = [ "network-online.target" ];
            # Same tmpfs starvation applies to `check`, which unpacks into
            # $TMPDIR while verifying — keep it on disk with the backup job.
            environment.TMPDIR = "/var/cache/restic-backups-${jobName}";
            # The restic module's generated wrapper carries the repository,
            # password file, and extra options (incl. rclone remotes).
            serviceConfig = {
              Type = "oneshot";
              # Same dir the backup unit gets; declared here too so the check
              # cannot run before it exists (TMPDIR above points into it).
              CacheDirectory = "restic-backups-${jobName}";
              # systemd only exports $HOME when User= is set. rclone needs it
              # to find rclone.conf; without it it shells out to `getent`,
              # which is not on this unit's PATH, and the check dies with
              # "didn't find section in config file". Mirror the backup unit.
              User = config.services.restic.backups.${jobName}.user;
              # Type=oneshot defaults to no start timeout. A wedged rclone or
              # REST connection would hang in `activating` forever — which is
              # not `failed`, so ServiceFailed never fires. Bound it clear of
              # the lock wait plus a --read-data-subset run.
              TimeoutStartSec = "6h";
              # Backups run hourly and this timer has a 6h random delay, so
              # overlap is routine; restic defaults to no lock retry and exits
              # 11 the moment it finds the repository locked.
              ExecStart = "/run/current-system/sw/bin/restic-${jobName} check --retry-lock=1h ${escapeShellArgs jobCfg.check.args}";
            };
          }
        )
      ) cfg)
    ];

    systemd.timers = mkMerge [
      (mapAttrs' (
        jobName: jobCfg:
        nameValuePair "restic-check-${jobName}" (
          mkIf (jobCfg.enable && jobCfg.check.enable) {
            wantedBy = [ "timers.target" ];
            timerConfig = {
              OnCalendar = jobCfg.check.interval;
              Persistent = true;
              RandomizedDelaySec = "6h";
            };
          }
        )
      ) cfg)
      (mapAttrs' (
        jobName: jobCfg:
        nameValuePair "restic-prune-${jobName}" (
          mkIf (prunes jobCfg) {
            wantedBy = [ "timers.target" ];
            timerConfig = {
              # Wednesday, away from the Monday check window (see the unit).
              OnCalendar = "Wed 03:00";
              Persistent = true;
              RandomizedDelaySec = "6h";
            };
          }
        )
      ) cfg)
    ];
  };
}

{
  config,
  lib,
  pkgs,
  ...
}:
let
  cleanup = import ../../pkgs/scripts/tmp-cleanup.nix { inherit pkgs; };
  home = config.users.users.kradalby.home;
in
{
  # Keep build scratch off RAM and swap. systemd-tmpfiles ages /tmp daily.
  boot.tmp.useTmpfs = lib.mkForce false;

  # tmpfiles cannot distinguish disposable scratch from a nested worktree.
  systemd.services.dev-scratch = {
    description = "Prune idle agent scratch and measure disk usage";
    path = [
      pkgs.coreutils
      pkgs.findutils
      pkgs.util-linux
    ];
    serviceConfig = {
      Type = "oneshot";
      Nice = 19;
      IOSchedulingClass = "idle";
    };
    script = ''
      set -eu
      # Containers leave root-owned files in tasks, which the user cannot delete.
      # -execdir, not -exec: the user can swap a parent directory for a symlink.
      if [ -d ${home}/.cache/tmp ]; then
        find ${home}/.cache/tmp -ignore_readdir_race -xdev -uid 0 -mtime +7 -execdir chown -h kradalby {} +
      fi
      runuser -u kradalby -- ${lib.getExe cleanup} --scratch-only -y

      dir=/var/lib/prometheus-node-exporter-textfile
      tmp=$(mktemp "$dir/.dev-scratch.XXXXXX")
      trap 'rm -f "$tmp"' EXIT
      measure() {
        bytes=0
        if [ -d "$2" ]; then
          usage=$(du -sxB1 -- "$2")
          bytes=''${usage%%[[:space:]]*}
        fi
        printf 'dev_scratch_bytes{area="%s"} %s\n' "$1" "$bytes"
      }
      {
        echo '# HELP dev_scratch_bytes Disk space used by temporary files and build caches.'
        echo '# TYPE dev_scratch_bytes gauge'
        measure tmp /tmp
        measure tasks ${home}/.cache/tmp
        measure go ${home}/.cache/go-build
        echo '# HELP dev_scratch_timestamp_seconds Unix time of the last successful cleanup and measurement.'
        echo '# TYPE dev_scratch_timestamp_seconds gauge'
        printf 'dev_scratch_timestamp_seconds %s\n' "$(date +%s)"
      } >"$tmp"
      chmod 0644 "$tmp"
      mv "$tmp" "$dir/dev-scratch.prom"
    '';
  };

  systemd.timers.dev-scratch = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "15min";
      OnCalendar = "*-*-* 03:07:00";
      Persistent = true;
    };
  };
}

# Restores the newest backup of each site beside the store and compares it with
# the ZFS snapshot it was made from. See ./README.md, Restore test.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # Away from the Monday checks and the Wednesday prunes. Jotta egress is
  # paid/slow: monthly.
  sites = {
    jotta = "*-*-15 12:20 UTC";
    ldn = "Sun 10:20 UTC";
    tjoda = "Sat 10:20 UTC";
  };
  unit = site: "stalwart-restore-test-${site}";

  # With the 30 minute timeout, a run is over before the next hour's snapshot
  # and backups. Incus snapshots the VM at 03:14.
  mayRun = pkgs.writeShellScript "stalwart-restore-test-may-run" ''
    minute=$(date -u +%-M)
    if [ "$minute" -lt 15 ] || [ "$minute" -ge 30 ] || [ "$(date -u +%-H)" -eq 3 ]; then
      echo "not now: start it between :15 and :29, and not at 03 UTC" >&2
      exit 1
    fi
    busy=$(systemctl list-units --plain --no-legend --state=activating 'restic-*.service')
    if [ -n "$busy" ]; then
      echo "not now, restic is running: $busy" >&2
      exit 1
    fi
  '';

  restoreTest = pkgs.writeShellApplication {
    name = "stalwart-restore-test";
    runtimeInputs = [
      config.boot.zfs.package
      pkgs.coreutils
      pkgs.diffutils
      pkgs.gawk
      pkgs.jq
    ];
    text = ''
      site=$1
      store=rpool/data/stalwart
      scratch=rpool/data/restore-test-$site
      dir=/run/restore-test/$site
      restic=/run/current-system/sw/bin/restic-$site

      metric() {
        local dir=/var/lib/prometheus-node-exporter-textfile tmp
        tmp=$(mktemp "$dir/.restore-test.XXXXXX")
        printf '# HELP %s See machines/mail.giga/restore-test.nix.\n# TYPE %s gauge\n%s{repo="%s"} %s\n' \
          "$1" "$1" "$1" "$site" "$2" >"$tmp"
        chmod 0644 "$tmp"
        mv "$tmp" "$dir/$1-$site.prom"
      }

      # Left by a power cut, where ExecStopPost did not run.
      if zfs list "$scratch" >/dev/null 2>&1; then zfs destroy -f "$scratch"; fi

      # Room for two stores, and never into the 80% where ZFSPoolSpaceWarning starts.
      quota=$((2 * $(zfs get -Hpo value logicalreferenced "$store") + 256 * 1024 * 1024))
      free=$(zfs get -Hpo value available rpool/data)
      if [ "$free" -lt $((quota + $(zpool get -Hpo value size rpool) / 5)) ]; then
        metric stalwart_restore_test_space_short 1
        echo "not enough free space: $free bytes for a restore of up to $quota" >&2
        exit 1
      fi
      metric stalwart_restore_test_space_short 0

      # Without the cache, or the restore proves less than the site holds.
      snapshot=$("$restic" --no-cache snapshots --json --path "/run/backup/$site/stalwart" |
        jq -er 'max_by(.time) // empty | "\(.id) \(.time)"')
      read -r id time <<<"$snapshot"
      taken=$(date -d "$time" +%s)
      if [ $(($(date +%s) - taken)) -gt 10800 ]; then
        echo "the newest backup is over 3 hours old: $snapshot" >&2
        exit 1
      fi
      # The backup reads the newest ZFS snapshot of its time.
      source=$(zfs list -Hpd1 -t snapshot -o creation,name -s creation "$store" |
        awk -v taken="$taken" '$1 <= taken { name = $2 } END { print name }')
      if [ -z "$source" ]; then
        echo "no ZFS snapshot from before the backup $snapshot" >&2
        exit 1
      fi

      # It holds plain mail. The key exists only in the kernel.
      head -c 32 /dev/urandom | basenc --base16 -w0 |
        zfs create -o encryption=aes-256-gcm -o keyformat=hex -o keylocation=prompt \
          -o canmount=noauto -o mountpoint="$dir" -o quota="$quota" "$scratch"
      zfs mount "$scratch"
      "$restic" --no-cache restore "$id:/run/backup/$site/stalwart" --target "$dir"

      # Two empty directories are equal too.
      [ -s "$dir/db/CURRENT" ]
      diff -rq "$dir" "/var/lib/stalwart/.zfs/snapshot/''${source#*@}"
      echo "$id equals $source"
      metric stalwart_restore_test_last_success_seconds "$(date +%s)"
    '';
  };
in
{
  systemd.services = lib.mapAttrs' (
    site: _:
    lib.nameValuePair (unit site) {
      description = "Restore the mail store from ${site} and compare it";
      wants = [ "network-online.target" ];
      # One at a time, also when started together by hand.
      after = [
        "network-online.target"
      ]
      ++ map (other: "${unit other}.service") (lib.filter (other: other < site) (lib.attrNames sites));
      unitConfig.RequiresMountsFor = "/var/lib/stalwart";
      serviceConfig = {
        Type = "oneshot";
        ExecCondition = mayRun;
        ExecStart = "${lib.getExe restoreTest} ${site}";
        ExecStopPost = pkgs.writeShellScript "${unit site}-cleanup" ''
          scratch=rpool/data/restore-test-${site}
          if ${config.boot.zfs.package}/bin/zfs list "$scratch" >/dev/null 2>&1; then
            ${config.boot.zfs.package}/bin/zfs destroy -f "$scratch"
          fi
        '';
        TimeoutStartSec = "30min";
      };
    }
  ) sites;

  # Not Persistent: catching up at boot ignores the clock. StalwartRestoreTestStale reports a missed run.
  systemd.timers = lib.mapAttrs' (
    site: calendar:
    lib.nameValuePair (unit site) {
      wantedBy = [ "timers.target" ];
      timerConfig.OnCalendar = calendar;
    }
  ) sites;
}

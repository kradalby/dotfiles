{ pkgs, ... }:
let
  dir = "/var/lib/prometheus-node-exporter-textfile";
  history = "/srv/tm-kristine/kristine-air.sparsebundle/com.apple.TimeMachine.SnapshotHistory.plist";
in
{
  systemd.services.timemachine-history = {
    description = "Report completed Time Machine snapshots to node_exporter";
    serviceConfig = {
      Type = "oneshot";
      TimeoutStartSec = "30s";
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateNetwork = true;
      PrivateTmp = true;
      ReadWritePaths = [ dir ];
      MemoryMax = "128M";
    };
    script = ''
      set -euo pipefail
      # Open client-controlled paths only as the share owner.
      latest=$(${pkgs.util-linux}/bin/runuser -u kristine -- \
        ${pkgs.bash}/bin/bash -c 'exec ${pkgs.python3}/bin/python3 -I ${./timemachine.py} < ${history}')
      tmp=$(mktemp ${dir}/timemachine.XXXXXX)
      trap 'rm -f "$tmp"' EXIT
      printf 'timemachine_server_last_success_timestamp_seconds{mac="kristine-air",destination="TimeMachineKristine"} %s\n' "$latest" > "$tmp"
      chmod 0644 "$tmp"
      mv "$tmp" ${dir}/timemachine.prom
    '';
  };

  systemd.timers.timemachine-history = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "2m";
      OnUnitActiveSec = "15m";
    };
  };
}

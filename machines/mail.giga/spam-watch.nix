{ pkgs, ... }:
let
  dir = "/var/lib/prometheus-node-exporter-textfile";
in
{
  systemd.services.stalwart-spam-watch = {
    description = "Export aggregate spam decisions and training health";
    after = [ "stalwart.service" ];
    wantedBy = [ "multi-user.target" ];
    startAt = "*:00,30";
    serviceConfig = {
      Type = "oneshot";
      TimeoutStartSec = "90s";
      PrivateNetwork = true;
      ProtectHome = true;
      ProtectSystem = "strict";
      ReadWritePaths = [ dir ];
      NoNewPrivileges = true;
    };
    path = [
      pkgs.systemd
      pkgs.jq
    ];
    script = ''
      set -euo pipefail
      tmp=$(mktemp ${dir}/stalwart-spam.prom.XXXXXX)
      trap 'rm -f "$tmp"' EXIT
      # Keep the last good scrape if the journal is unavailable.
      journalctl -u stalwart.service --since '48 hours ago' --no-pager -o json \
        -g '^(AI spam verdict|AI API error|AI model circuit breaker open|Spam classifier training completed|Spam classifier model not ready|Training sample not found|Possible spam message ingested|Message ingested)' \
        --output-fields=MESSAGE,TYPE,PROBABILITY,ELAPSED \
        | jq -esr --argjson now "$(date +%s)" -f ${./spam-watch.jq} >"$tmp"
      chmod 0644 "$tmp"
      mv "$tmp" ${dir}/stalwart-spam.prom
    '';
  };
}

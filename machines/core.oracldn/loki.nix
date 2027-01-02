# Logs of hosts that can lose the disk their own logs are on: Alloy receives
# syslog and writes it to Loki. See loki.md.
{ config, lib, ... }:
let
  hosts = import ../../metadata/remote-syslog.nix;
  lokiPort = 63465;
  alloyPort = 63466;
in
{
  services.loki = {
    enable = true;
    configuration = {
      # No login of its own, so loopback only. Grafana is the way in.
      auth_enabled = false;
      server = {
        http_listen_address = "127.0.0.1";
        http_listen_port = lokiPort;
        grpc_listen_address = "127.0.0.1";
        grpc_listen_port = 63467;
      };
      common = {
        instance_addr = "127.0.0.1";
        path_prefix = config.services.loki.dataDir;
        replication_factor = 1;
        ring.kvstore.store = "inmemory";
        storage.filesystem = {
          chunks_directory = "${config.services.loki.dataDir}/chunks";
          rules_directory = "${config.services.loki.dataDir}/rules";
        };
      };
      schema_config.configs = [
        {
          from = "2027-01-01";
          store = "tsdb";
          object_store = "filesystem";
          schema = "v13";
          index = {
            prefix = "index_";
            period = "24h";
          };
        }
      ];
      compactor = {
        retention_enabled = true;
        delete_request_store = "filesystem";
      };
      limits_config = {
        retention_period = "90d";
        # A host in trouble can log without end, and this disk is shared.
        ingestion_rate_mb = 1;
        ingestion_burst_size_mb = 16;
      };
      analytics.reporting_enabled = false;
    };
  };

  services.alloy = {
    enable = true;
    extraFlags = [
      "--server.http.listen-addr=127.0.0.1:${toString alloyPort}"
      "--disable-reporting"
    ];
  };
  systemd.services.alloy.serviceConfig.AmbientCapabilities = [ "CAP_NET_BIND_SERVICE" ];

  environment.etc."alloy/config.alloy".text = ''
    loki.relabel "syslog" {
      forward_to = []

      // The address, not the name in the message: a sender can write any name.
      rule {
        source_labels = ["__syslog_connection_ip_address"]
        target_label  = "host"
      }
    ${lib.concatStrings (
      lib.mapAttrsToList (host: ip: ''
        rule {
          source_labels = ["__syslog_connection_ip_address"]
          regex         = `${lib.escapeRegex ip}`
          target_label  = "host"
          replacement   = "${host}"
        }
      '') hosts
    )}
      rule {
        source_labels = ["__syslog_message_app_name"]
        target_label  = "app"
      }
      rule {
        source_labels = ["__syslog_message_severity"]
        target_label  = "level"
      }
    }

    // UDP: a dying host has no connection to set up, and no sender that blocks.
    loki.source.syslog "remote" {
      listener {
        address  = "0.0.0.0:514"
        protocol = "udp"
        labels   = { job = "syslog" }
      }
      relabel_rules = loki.relabel.syslog.rules
      forward_to    = [loki.write.local.receiver, loki.process.count.receiver]
    }

    loki.write "local" {
      endpoint {
        url = "http://127.0.0.1:${toString lokiPort}/loki/api/v1/push"
      }
    }

    // Lines per sender, for the alert on a sender that went quiet. The label is
    // "source", because "host" is the scraped host in Prometheus.
    loki.process "count" {
      forward_to = []

      stage.labels {
        values = { source = "host" }
      }
      stage.label_keep {
        values = ["source"]
      }
      stage.metrics {
        metric.counter {
          name              = "lines_total"
          prefix            = "remote_syslog_"
          description       = "Log lines received from a remote host."
          action            = "inc"
          match_all         = true
          max_idle_duration = "24h"
        }
      }
    }
  '';

  networking.firewall.interfaces.tailscale0.allowedUDPPorts = [ 514 ];
}

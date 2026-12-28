let
  labels = {
    mac = "kristine-air";
    destination = "TimeMachineKristine";
  };
  identity = ''mac="${labels.mac}",destination="${labels.destination}"'';
  dataset = ''host="core-tjoda",name="storage/timemachine-kristine"'';
  client = name: ''max(timemachine_${name}{job="timemachine",${identity}})'';
  history = ''max(timemachine_server_last_success_timestamp_seconds{job="nodes",host="core-tjoda",${identity}})'';
  collected = ''max(node_textfile_mtime_seconds{host="core-tjoda",file="/var/lib/prometheus-node-exporter-textfile/timemachine.prom"})'';
  available = "max(zfs_dataset_available_bytes{${dataset}})";
  quota = "max(zfs_dataset_quota_bytes{${dataset}})";
  pushed = ''max(push_time_seconds{job="timemachine",${identity}})'';
  checked = client "last_check_timestamp_seconds";
  warningAge = toString (5 * 24 * 3600);
  stale =
    metric: "absent(${metric}) or time() - ${metric} > ${warningAge} or ${metric} > time() + 300";
  fresh = "time() - ${checked} <= 5400 and time() - ${pushed} <= 5400";
  missing = builtins.concatStringsSep " or " (
    map (name: "absent(${client name})") [
      "last_success_timestamp_seconds"
      "completion_check_success"
      "automatic_backups_enabled"
      "destination_configured"
      "destination_reachable"
      "last_restore_test_timestamp_seconds"
    ]
  );
  rule = alert: severity: expr: summary: {
    inherit alert expr;
    labels = labels // {
      inherit severity;
    };
    annotations = { inherit summary; };
  };
in
{
  name = "timemachine";
  rules = [
    # Age remains meaningful while the Mac is asleep or away. A stale reporter
    # cannot prove a failed attempt, and client writes cannot reset this clock.
    (rule "TimeMachineBackupStale" "warning"
      "time() - ${history} > ${warningAge} and time() - ${history} <= 604800"
      "No completed network backup from kristine-air for five days"
    )
    (rule "TimeMachineBackupStale" "critical" "time() - ${history} > 604800"
      "No completed network backup from kristine-air for seven days"
    )
    (
      (rule "TimeMachineHistoryMissing" "critical"
        "absent(${history}) or absent(${collected}) or time() - ${collected} > 3600"
        "Cannot read current TimeMachineKristine snapshot history on core-tjoda"
      )
      // {
        for = "15m";
      }
    )
    (
      (rule "TimeMachineClientStale" "warning" "(${stale checked}) or (${stale pushed}) or ${missing}"
        "Missing or stale kristine-air report. Check sleep, travel and the collector"
      )
      // {
        for = "30m";
      }
    )
    (rule "TimeMachineAutomaticDisabled" "warning"
      "${client "automatic_backups_enabled"} == 0 and ${fresh}"
      "Automatic backups disabled on kristine-air"
    )
    (rule "TimeMachineDestinationMissing" "warning"
      "${client "destination_configured"} == 0 and ${fresh}"
      "TimeMachineKristine is no longer configured on kristine-air"
    )
    (
      (rule "TimeMachineCompletionCheckFailed" "warning"
        "${client "completion_check_success"} == 0 and ${client "destination_reachable"} == 1 and ${client "destination_configured"} == 1 and ${fresh}"
        "kristine-air cannot check completed backups on the reachable destination"
      )
      // {
        for = "30m";
      }
    )
    (rule "TimeMachineRestoreOverdue" "warning"
      "time() - ${client "last_restore_test_timestamp_seconds"} > 7776000"
      "Test a restore from TimeMachineKristine. No recorded success in 90 days"
    )
    (
      (rule "TimeMachineSpaceLow" "warning"
        "${available} < 200 * 1024^3 or absent(${available}) or absent(${quota}) or ${quota} != 2000 * 1024^3"
        "Check TimeMachineKristine headroom, ZFS quota and exporter"
      )
      // {
        for = "15m";
      }
    )
  ];
}

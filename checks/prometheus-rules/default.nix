{
  pkgs,
  self,
  inputs,
  ...
}:
let
  # The exact rules core.oracldn deploys: inline rule groups from its config,
  # plus the sloth burn-rate rules recompiled from the same spec (sloth
  # generate is pure, so this matches the aarch64 build bit-for-bit).
  inlineRules = pkgs.writeText "rules.json" (
    builtins.head self.nixosConfigurations.core-oracldn.config.services.prometheus.rules
  );

  # yaml (1.1) prepends a %YAML directive that sloth cannot load.
  yaml = pkgs.formats.yaml_1_2 { };
  sloSpec = yaml.generate "homelab-slos.yaml" (import ../../machines/core.oracldn/slo-spec.nix);
  slothRules = pkgs.runCommand "sloth-rules.yaml" { nativeBuildInputs = [ pkgs.sloth ]; } ''
    sloth generate -i ${sloSpec} -o $out
  '';

  # Use the same source selection as the deployed rules.
  aspargesRules = import ../../machines/core.oracldn/asparges-rules.nix { inherit inputs pkgs; };
  betaRules = aspargesRules self.nixosConfigurations.core-oracldn.config.services.asparges;
  productionRules = aspargesRules self.nixosConfigurations.web-giga.config.services.asparges;

  # Alerts that predate the "an alert with no test is not done" convention.
  # This list may only shrink: a NEW inline alert without a promtool test fails
  # the check (add a case to tests.yaml), and an entry here that has since been
  # tested or removed must be deleted from this list. Chip away at it over time.
  grandfatheredUntested = pkgs.writeText "grandfathered-untested.txt" (
    builtins.concatStringsSep "\n" [
      "AlertmanagerConfigReloadFailed"
      "CPUPressure"
      "ConntrackNearLimit"
      "ExporterDown"
      "FileDescriptorsNearLimit"
      "GarageUnhealthy"
      "HighCPULoad"
      "HttpsProbeSlow"
      "HypervisorHighCPU"
      "HypervisorLowDisk"
      "IncusDaemonDown"
      "IncusDaemonRestarted"
      "IncusInstanceMemoryPressure"
      "IncusInstanceNetworkErrors"
      "IncusInstanceOOMKill"
      "IncusInstanceSwapHigh"
      "InstanceLowBootDiskAbs"
      "InstanceLowDiskAbs"
      "InstanceLowDiskPerc"
      "InstanceLowDiskPrediction12Hours"
      "InstanceLowMem"
      "LitestreamReplicaOpErrors"
      "LitestreamVerifyErrors"
      "MemoryPressure"
      "NetworkInterfaceErrors"
      "NginxLogParseErrors"
      "OOMKill"
      "PostfixQueueBacklog"
      "PostgreSQLDown"
      "PostgresqlBackupStale"
      "PrometheusNotificationErrors"
      "PrometheusRuleEvalFailures"
      "PrometheusTSDBErrors"
      "PushgatewayGroupStale"
      "ResticBackupStale"
      "ResticBackupStaleJotta"
      "SMARTDiskTemperature"
      "SMARTDiskUnhealthy"
      "ServiceFlapping"
      "ServiceRestartLoop"
      "SfiberProxyDown"
      "SwapThrash"
      "SyncthingFolderConflicts"
      "SyncthingFolderError"
      "SyncthingFolderStuck"
      "SyncthingNoConnections"
      "TailscaledRouteApprovalPending"
      "TimeMachineFlatline"
      "TjodaPingDown"
      "TsnixcacheDiskFull"
      "TsnixcacheGCErrors"
      "ZFSPoolMissing"
      "ZFSPoolSpaceCritical"
      "ZFSPoolSpaceWarning"
      "ZFSPoolUnhealthy"
    ]
  );
in
pkgs.runCommand "prometheus-rule-tests"
  {
    nativeBuildInputs = [
      pkgs.prometheus.cli
      pkgs.jq
    ];
  }
  ''
    # Synthetic journal records. Exercise window boundaries without sending mail.
    jq -esr --argjson now 200000 -f ${../../machines/mail.giga/spam-watch.jq} >spam.prom <<'EVENTS'
    {"__REALTIME_TIMESTAMP":"199000000000","MESSAGE":"AI spam verdict","TYPE":"automatic","PROBABILITY":"0.89999998","ELAPSED":"2340"}
    {"__REALTIME_TIMESTAMP":"178400000000","MESSAGE":"Possible spam message ingested"}
    {"__REALTIME_TIMESTAMP":"110000000000","MESSAGE":"Message ingested"}
    {"__REALTIME_TIMESTAMP":"190000000000","MESSAGE":"Spam classifier training completed"}
    EVENTS
    promtool check metrics <spam.prom
    grep -Fx 'stalwart_watch_events{window="6h",event="high"} 1' spam.prom
    grep -Fx 'stalwart_watch_events{window="6h",event="junk"} 0' spam.prom
    grep -Fx 'stalwart_watch_events{window="24h",event="junk"} 1' spam.prom
    grep -Fx 'stalwart_watch_events{window="prior24h",event="normal"} 1' spam.prom
    grep -Fx 'stalwart_watch_last_training_seconds 190000' spam.prom

    substitute ${./tests.yaml} tests.yaml \
      --subst-var-by rules ${inlineRules} \
      --subst-var-by sloth ${slothRules}
    substitute ${./tests-long.yaml} tests-long.yaml --subst-var-by rules ${inlineRules}
    promtool check rules ${inlineRules} ${slothRules} ${betaRules} ${productionRules}
    for rules in ${betaRules} ${productionRules}; do
      grep -q AspargesCalendarHidden "$rules"
    done
    promtool test rules tests.yaml tests-long.yaml

    # Enforce docs/conventions/services.md: every inline alert carries a test.
    jq -r '.groups[].rules[] | select(.alert) | .alert' ${inlineRules} | sort -u >alerts.txt
    grep -ohE 'alertname: [A-Za-z0-9]+' tests.yaml tests-long.yaml | awk '{print $2}' | sort -u >tested.txt
    sort -u ${grandfatheredUntested} >allow.txt
    comm -23 alerts.txt tested.txt >untested.txt

    new=$(comm -23 untested.txt allow.txt)
    if [ -n "$new" ]; then
      echo "These alerts have no promtool test in checks/prometheus-rules/tests.yaml:" >&2
      echo "$new" >&2
      echo "Add a test case (an alert with no test is not done), or grandfather it in default.nix." >&2
      exit 1
    fi

    stale=$(comm -13 untested.txt allow.txt)
    if [ -n "$stale" ]; then
      echo "These alerts are grandfathered but are now tested or removed — delete them from default.nix:" >&2
      echo "$stale" >&2
      exit 1
    fi

    touch $out
  ''

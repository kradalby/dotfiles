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

  # asparges' rules, generated here for this system from the arguments
  # core.oracldn passes; their promtool tests live in the asparges repo.
  aspargesCfg = self.nixosConfigurations.core-oracldn.config.services.asparges;
  aspargesRules = inputs.asparges.lib.prometheusRules {
    inherit pkgs;
    job = aspargesCfg.hostname;
    calendar = aspargesCfg.calendarURL != null;
  };

  # Rules shipped by services and in-repo packages; their promtool tests live
  # beside each one's code.
  packageRules = [
    (inputs.ghdl.lib.prometheusRules {
      inherit pkgs;
      job = "ghdl";
    })
    (inputs.tsnixcache.lib.prometheusRules {
      inherit pkgs;
      job = "tsnixcache";
    })
    (inputs.ts1p.lib.prometheusRules {
      inherit pkgs;
      job = "ts1p";
    })
    (pkgs.energyd.prometheusRules { job = "energyd"; })
    (pkgs.oci-usage-exporter.prometheusRules { job = "oci-usage"; })
    (pkgs.github-star-feed.prometheusRules { job = "github-star-feed"; })
  ];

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
      "HeadscaleNodestoreEmpty"
      "HeadscaleQueueBacklog"
      "HeadscaleResourceExhaustion"
      "HighCPULoad"
      "HttpsProbeDown"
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
      "ResticRepoNoNewSnapshots"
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
      "TlsCertExpiringSoon"
      "TlsCertExpiryCritical"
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
    substitute ${./tests.yaml} tests.yaml \
      --subst-var-by rules ${inlineRules} \
      --subst-var-by sloth ${slothRules}
    promtool check rules ${inlineRules} ${slothRules} ${aspargesRules} ${pkgs.lib.concatStringsSep " " packageRules}
    promtool test rules tests.yaml

    # Enforce docs/conventions/services.md: every inline alert carries a test.
    jq -r '.groups[].rules[] | select(.alert) | .alert' ${inlineRules} | sort -u >alerts.txt
    grep -oE 'alertname: [A-Za-z0-9]+' tests.yaml | awk '{print $2}' | sort -u >tested.txt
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

{
  lib,
  pkgs,
  kn,
  buildGoModule,
  runCommand,
}:
buildGoModule (finalAttrs: {
  pname = "oci-usage-exporter";
  version = "0.1.0";

  src = ./.;

  vendorHash = "sha256-UJgOnH35cdkn3TDoIzvTDbUzEjoi1t84RUdWmrXt3+w=";

  env.CGO_ENABLED = 0;

  passthru = {
    # The alert rules for one fleet: a rules file for
    # services.prometheus.ruleFiles, every selector scoped to job.
    prometheusRules =
      { job }:
      runCommand "oci-usage.rules.yaml" { } ''
        ${finalAttrs.finalPackage}/bin/oci-usage-exporter alerts ${lib.escapeShellArg job} > $out
      '';

    # promtool check + test, and no alert without a test.
    tests.prometheus-rules = kn.prometheusRules {
      inherit pkgs;
      name = "oci-usage";
      src = runCommand "oci-usage-alerts" { } ''
        mkdir $out
        cp ${finalAttrs.passthru.prometheusRules { job = "oci-usage"; }} $out/oci-usage.rules.yaml
        cp ${./alerts.test.yaml} $out/tests.yaml
      '';
    };
  };

  meta = {
    description = "Prometheus exporter for current-month Oracle Cloud spend";
    license = lib.licenses.eupl12;
    mainProgram = "oci-usage-exporter";
  };
})

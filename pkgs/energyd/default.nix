{
  lib,
  pkgs,
  kn,
  buildGoModule,
  runCommand,
}:
buildGoModule (finalAttrs: {
  pname = "energyd";
  version = "0.1.0";

  src = ./.;

  vendorHash = "sha256-Y6uknb6kO6hw+s0rccy7fOVYP+eT8akwkt2AmNXZ2YQ=";

  env.CGO_ENABLED = 0;

  passthru = {
    # The alert rules for one fleet: a rules file for
    # services.prometheus.ruleFiles, every selector scoped to job.
    prometheusRules =
      { job }:
      runCommand "energyd.rules.yaml" { } ''
        ${finalAttrs.finalPackage}/bin/energyd alerts --job ${lib.escapeShellArg job} > $out
      '';

    # promtool check + test, and no alert without a test.
    tests.prometheus-rules = kn.prometheusRules {
      inherit pkgs;
      name = "energyd";
      src = runCommand "energyd-alerts" { } ''
        mkdir $out
        cp ${finalAttrs.passthru.prometheusRules { job = "energyd"; }} $out/energyd.rules.yaml
        cp ${./cmd/energyd/alerts.test.yaml} $out/tests.yaml
      '';
    };
  };

  meta = {
    description = "Ledger of what energy costs this home, from NextEnergy, day-ahead prices and the P1 meter";
    license = lib.licenses.eupl12;
    mainProgram = "energyd";
  };
})

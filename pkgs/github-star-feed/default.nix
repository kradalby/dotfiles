{
  lib,
  pkgs,
  kn,
  buildGoModule,
  runCommand,
}:
buildGoModule (finalAttrs: {
  pname = "github-star-feed";
  version = "0.1.0";

  src = ./.;

  vendorHash = "sha256-kwmlJZtnN+SdLjxSsWs6rGv1I/8yGQv1maNLesK6eRI=";

  env.CGO_ENABLED = 0;

  passthru = {
    # The alert rules for one fleet: a rules file for
    # services.prometheus.ruleFiles, every selector scoped to job.
    prometheusRules =
      { job }:
      runCommand "github-star-feed.rules.yaml" { } ''
        ${finalAttrs.finalPackage}/bin/github-star-feed alerts ${lib.escapeShellArg job} > $out
      '';

    # promtool check + test, and no alert without a test.
    tests.prometheus-rules = kn.prometheusRules {
      inherit pkgs;
      name = "github-star-feed";
      src = runCommand "github-star-feed-alerts" { } ''
        mkdir $out
        cp ${
          finalAttrs.passthru.prometheusRules { job = "github-star-feed"; }
        } $out/github-star-feed.rules.yaml
        cp ${./alerts.test.yaml} $out/tests.yaml
      '';
    };
  };

  meta = {
    description = "GitHub private feed filtered to star and follow events";
    license = lib.licenses.eupl12;
    mainProgram = "github-star-feed";
  };
})

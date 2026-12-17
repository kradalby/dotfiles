{
  lib,
  buildGoModule,
  runCommand,
  prometheus,
}:
buildGoModule (finalAttrs: {
  pname = "dashboards";
  version = "0.1.0";

  src = ./.;

  vendorHash = "sha256-bRQVbRICu9QkZgvkmQI9iq03O8B3y/kCxXAPCSD+GdA=";

  env.CGO_ENABLED = 0;

  # Tests check panels against the metrics and fields of the services they chart,
  # because a rename there leaves a panel silently empty here.
  env.ENERGYD_SRC = "${../energyd}";
  # The fleet dashboard copies the disk alerts' filter and the backup alerts'
  # age limits; its tests hold the copies to this file.
  env.MONITORING_NIX = "${../../machines/core.oracldn/monitoring.nix}";
  # Query tests evaluate PromQL against fixtures; without promtool they skip.
  env.PROMTOOL = lib.getExe' prometheus.cli "promtool";

  # Build() validates each model, so a broken dashboard fails this derivation
  # rather than shipping.
  passthru.grafanaDashboards = runCommand "fleet-grafana-dashboards" { } ''
    mkdir -p $out
    ${finalAttrs.finalPackage}/bin/dashboards -out $out
  '';

  meta = {
    description = "Grafana dashboards that chart several fleet services side by side";
    license = lib.licenses.eupl12;
    mainProgram = "dashboards";
  };
})

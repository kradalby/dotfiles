{
  lib,
  buildGoModule,
}:
buildGoModule {
  pname = "oci-usage-exporter";
  version = "0.1.0";

  src = ./.;

  vendorHash = "sha256-7EVcFsthJKFELgyqaBNgX4Mvi9JuZkDpPZarNrc++Yg=";

  env.CGO_ENABLED = 0;

  meta = {
    description = "Prometheus exporter for current-month Oracle Cloud spend";
    license = lib.licenses.eupl12;
    mainProgram = "oci-usage-exporter";
  };
}

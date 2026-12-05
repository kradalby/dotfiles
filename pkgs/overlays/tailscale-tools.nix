{
  src,
  version,
  buildGoModule,
  lib,
  installShellFiles,
}:
buildGoModule rec {
  pname = "tailscale-tools";
  inherit src version;

  vendorHash = "sha256-NCb6McDN52eo4QAeLyMTg7U7pNPeX91yy85LGv9sNJA=";
  subPackages = [
    "cmd/proxy-to-grafana"
    "cmd/nginx-auth"
    "cmd/nardump"
  ];
}

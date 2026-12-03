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

  vendorHash = "sha256-OtxkMh/cpH2wN0+yThIRCVgtTwzK7rCqDl0LDgrVEYg=";
  subPackages = [
    "cmd/proxy-to-grafana"
    "cmd/nginx-auth"
    "cmd/nardump"
  ];
}

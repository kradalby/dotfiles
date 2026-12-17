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

  vendorHash = "sha256-PDsbDN69ydj47TglvkmNDVDIqYGZP3FRLUtTd4ou+kk=";
  subPackages = [
    "cmd/proxy-to-grafana"
    "cmd/nginx-auth"
    "cmd/nardump"
  ];
}

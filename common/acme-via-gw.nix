# Names moving from this host to gw.giga: hand gw their HTTP-01 challenges, so
# it holds the certificate before DNS moves. Not `acmeFallbackHost`: nixpkgs
# ignores it when the local certificate is DNS-01 (./acme.nix).
names:
{ lib, ... }:
{
  services.nginx.virtualHosts = lib.genAttrs names (_: {
    locations."^~ /.well-known/acme-challenge/".proxyPass = "http://185.243.216.95";
  });
}

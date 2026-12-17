# The shared public front door: nginx terminates TLS for every name on the
# shared IPv4 and gw's published IPv6, and proxies plain HTTP to backends on
# `internal`. No app code runs here; gw sees every segment. Backends see
# gw as 10.60.10.1 and admit only that source.
#
# Every certificate is HTTP-01: the DNS-edit token stays off
# the router, so a name gets its cert only once it resolves here.
{ lib, ... }:
let
  # Off until headscale.giga serves these names and their DNS points at gw:
  # with DNS elsewhere every deploy would fail ACME for them.
  headscaleCutover = false;

  # headscale holds long-poll and upgraded (tailscale-control-protocol)
  # connections open; buffering or short timeouts drop clients.
  headscale = port: {
    proxyPass = "http://10.60.10.16:${toString port}";
    denyPaths = [ "/metrics" ];
    extraConfig = ''
      keepalive_requests          100000;
      keepalive_timeout           160s;
      proxy_buffering             off;
      proxy_connect_timeout       75;
      proxy_ignore_client_abort   on;
      proxy_read_timeout          900s;
      proxy_send_timeout          600;
      send_timeout                600;
    '';
  };
in
{
  imports = [ ../../common/nginx.nix ];

  security.acme = {
    acceptTerms = true;
    defaults = {
      email = "kristoffer@dalby.cc";
      group = "nginx";
      # No dnsProvider: every cert is HTTP-01 from nginx's challenge root.
      webroot = "/var/lib/acme/acme-challenge";
    };
  };

  # Attr name is the domain; modules/vhost.nix provisions the cert and vhost.
  services.vhost = lib.mkIf headscaleCutover {
    "headscale.sandefjordfiber.no" = headscale 8081;
    "headscale.kradalby.no" = headscale 8082;
    "vpn.headscale.net" = headscale 8083;
  };
}

# The shared public front door: nginx terminates TLS for every name on the
# shared IPv4 and gw's published IPv6, and proxies plain HTTP to backends on
# `internal`. No app code runs here; gw sees every segment. Backends see
# gw as 10.60.10.1 and admit only that source. network.nix decides which
# addresses reach 80/443.
#
# Every certificate is HTTP-01: the DNS-edit token stays off the router, so a
# name gets its cert only once it resolves here.
{ lib, ... }:
let
  # headscale names whose DNS already points at gw. They migrate one at a
  # time: move DNS for the name, add it here, deploy gw. A name listed early
  # fails ACME on every deploy.
  headscaleCutover = [ ];

  headscalePorts = {
    "headscale.sandefjordfiber.no" = 8081;
    "headscale.kradalby.no" = 8082;
    "vpn.headscale.net" = 8083;
  };

  # headscale holds long-poll and upgraded (tailscale-control-protocol)
  # connections open; buffering or short timeouts drop clients.
  headscale = name: {
    proxyPass = "http://10.60.10.16:${toString headscalePorts.${name}}";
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
      # The servers these names leave send HSTS; clients must not lose it,
      # nor get a weaker policy than the one they hold.
      add_header Strict-Transport-Security "max-age=31536000${
        lib.optionalString (name == "headscale.sandefjordfiber.no") "; includeSubdomains; preload"
      }" always;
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
  services.vhost = lib.genAttrs headscaleCutover headscale;

  # Unknown Host or SNI gets nothing, rather than the first vhost's backend
  # and certificate.
  services.nginx.virtualHosts."_" = {
    default = true;
    rejectSSL = true;
    locations."/".return = "444";
  };
}

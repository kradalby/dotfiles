# The shared public front door: nginx terminates TLS for every name on the
# shared IPv4 and gw's published IPv6, and proxies plain HTTP to backends on
# `internal`. No app code runs here; gw sees every segment. Backends see
# gw as 10.60.10.1 and admit only that source. network.nix decides which
# addresses reach 80/443.
#
# Every certificate is HTTP-01: the DNS-edit token stays off the router. How to
# move a name here: README.md.
{ lib, ... }:
let
  # headscale names served from here. They migrate one at a time.
  headscaleCutover = [ ];

  headscalePorts = {
    "headscale.sandefjordfiber.no" = 8081;
    "headscale.kradalby.no" = 8082;
    "vpn.headscale.net" = 8083;
  };

  # Apps on web.giga (its `appPorts`).
  webPorts = {
    "kradalby.no" = 56661;
    "hvor.kradalby.no" = 56664;
    "leidenquiz.kradalby.no" = 56670;
    "files.kradalby.no" = 56671;
    "aspargesgaarden.no" = 63464;
  };

  # Further names of a site: each redirects to it, path kept. Every name has a
  # certificate of its own, so one with broken DNS cannot stop the others.
  redirects = {
    "www.aspargesgaarden.no" = "aspargesgaarden.no";
    # aspargesgården.no
    "xn--aspargesgrden-xfb.no" = "aspargesgaarden.no";
    "www.xn--aspargesgrden-xfb.no" = "aspargesgaarden.no";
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
      # No name may get a weaker HSTS policy here than its old server sent.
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
    certs = lib.mapAttrs (domain: _: { inherit domain; }) redirects;
    defaults = {
      email = "kristoffer@dalby.cc";
      group = "nginx";
      # No dnsProvider: every cert is HTTP-01 from nginx's challenge root.
      webroot = "/var/lib/acme/acme-challenge";
    };
  };

  # Attr name is the domain; modules/vhost.nix provisions the cert and vhost.
  services.vhost =
    lib.genAttrs headscaleCutover headscale
    // lib.mapAttrs (_: port: { proxyPass = "http://10.60.10.17:${toString port}"; }) webPorts;

  services.nginx.virtualHosts = lib.mapAttrs (name: target: {
    forceSSL = true;
    useACMEHost = name;
    globalRedirect = target;
    extraConfig = ''
      access_log /var/log/nginx/${name}.access.log;
    '';
  }) redirects;
}

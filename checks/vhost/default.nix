# modules/vhost.nix renders on both ACME setups the fleet uses: gw.giga's
# HTTP-01 defaults and common/acme.nix's DNS-01 (gigabuilder). gw's own
# entries stay empty until a name moves, so its build alone tests nothing.
{ pkgs, self }:
let
  lib = pkgs.lib;
  vhost = {
    proxyPass = "http://127.0.0.1:8080";
    denyPaths = [ "/metrics" ];
    extraConfig = "proxy_buffering off;";
  };
  with' =
    host: name: v:
    (self.nixosConfigurations.${host}.extendModules {
      modules = [ { services.vhost.${name} = v; } ];
    }).config;
  gw = with' "gw-giga" "http.example" vhost;
  builder = with' "gigabuilder" "dns.example" vhost;
  rejected =
    path:
    !(builtins.tryEval (
      builtins.deepSeq
        (with' "gw-giga" "bad.example" (vhost // { denyPaths = [ path ]; }))
        .services.nginx.virtualHosts."bad.example".locations
        true
    )).success;
  conf = c: c.environment.etc."nginx/nginx.conf".source;
in
assert gw.security.acme.certs."http.example".dnsProvider == null;
assert gw.security.acme.certs."http.example".webroot == "/var/lib/acme/acme-challenge";
assert builder.security.acme.certs."dns.example".dnsProvider == "cloudflare";
assert builder.security.acme.certs."dns.example".webroot == null;
assert lib.all rejected [
  "/"
  "~ ^/x"
  "= /metrics"
  "@named"
  "/a b"
];
pkgs.runCommand "vhost-check" { } ''
  set -eu
  # server_name to the end of its server block, one vhost at a time.
  block() { sed -n "/server_name $2;/,/^    }/p" "$1"; }
  for f in ${conf gw}:http.example ${conf builder}:dns.example; do
    file=''${f%:*} name=''${f#*:}
    block "$file" "$name" | grep -A2 'location /metrics {' | grep -q 'deny all;'
    block "$file" "$name" | grep -q 'proxy_buffering off;'
  done
  block ${conf gw} http.example | grep -q 'location ^~ /.well-known/acme-challenge/'
  if block ${conf builder} dns.example | grep -q acme-challenge; then exit 1; fi
  # A bare address has no SNI: the default server needs its certificate.
  block ${conf gw} _ | grep -q 'ssl_certificate /var/lib/acme/gw-ip/'
  block ${conf gw} _ | grep -q 'return 444;'
  touch $out
''

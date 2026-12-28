{ lib, ... }:
let
  passwordFile = ../../secrets/timemachine-htpasswd.age;
in
{
  # Enrol separately. nginx refuses authentication until the file exists.
  age.secrets.timemachine-htpasswd = lib.mkIf (builtins.pathExists passwordFile) {
    file = passwordFile;
    owner = "nginx";
  };

  services.nginx.virtualHosts."pushgateway.dalby.ts.net" = {
    listen = [
      {
        addr = "127.0.0.1";
        port = 19091;
      }
    ];
    locations."/".return = "404";
    locations."= /timemachine" = {
      basicAuthFile = "/run/agenix/timemachine-htpasswd";
      proxyPass = "http://127.0.0.1:9091/metrics/job/timemachine/mac/kristine-air/destination/TimeMachineKristine";
      extraConfig = ''
        if ($request_method != PUT) { return 405; }
        if ($args != "") { return 400; }
        client_max_body_size 2k;
        proxy_set_header Authorization "";
        proxy_set_header Content-Type "text/plain; version=0.0.4";
        proxy_set_header Content-Encoding "";
      '';
    };
  };
}

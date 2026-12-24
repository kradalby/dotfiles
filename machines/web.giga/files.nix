# files.kradalby.no, a static file dump: copy files to /var/lib/files.
# gw.giga terminates TLS and proxies here.
{
  my.web.stateful.files = [ "." ];

  # Not common/nginx.nix, which opens port 80.
  services.nginx = {
    enable = true;
    virtualHosts."files.kradalby.no" = {
      # The firewall admits gw only (appPorts).
      listen = [
        {
          addr = "0.0.0.0";
          port = 56671;
        }
      ];
      locations."/" = {
        root = "/var/lib/files";
        extraConfig = "autoindex on;";
      };
    };
  };

  # Without its dataset it would serve an empty list.
  systemd.services.nginx.unitConfig = {
    AssertPathIsMountPoint = "/var/lib/files";
    RequiresMountsFor = "/var/lib/files";
  };
}

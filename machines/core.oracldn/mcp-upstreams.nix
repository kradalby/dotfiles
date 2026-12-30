# What MCPHub on mcp.giga reads from services on this host. Each gets a Tailscale
# service that carries only its MCP or API path.
{ config, ... }:
let
  umamiPort = 63486;
  freshrss = config.containers.freshrss.localAddress;
in
{
  services.umami.settings.MCP_ENABLED = "1";

  services.nginx.virtualHosts = {
    # Umami's vhost is public; its MCP is for the hub only.
    "umami.kradalby.no".locations."/mcp".return = "404";
    umami-mcp = {
      listen = [
        {
          addr = "127.0.0.1";
          port = umamiPort;
        }
      ];
      locations = {
        "= /mcp" = {
          proxyPass = "http://127.0.0.1:${toString config.services.umami.settings.PORT}";
          extraConfig = "proxy_buffering off;";
        };
        "/".return = "404";
      };
    };
  };

  services.tailscale.services = {
    umami-mcp.endpoints."tcp:80" = "http://127.0.0.1:${toString umamiPort}";
    # The container's health vhost: the Google Reader API, which needs the API
    # password, and not the passwordless pages.
    rss-api.endpoints."tcp:80" = "http://${freshrss}:63468";
  };
}

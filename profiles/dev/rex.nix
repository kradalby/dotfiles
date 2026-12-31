# Dev boxes drive each other's Rex: a full shell as kradalby, both ways.
# The tailnet policy (infrastructure/tailscale) decides which boxes connect:
# dev.oracfurt has tag:dev too, and is not one of them.
{ config, lib, ... }:
let
  # Beside Serve's port. Serve does not say which tagged device is calling.
  port = 7298;
  self = "${config.networking.hostName}-${lib.head (lib.splitString "." config.networking.domain)}";
  peers = lib.remove self [
    "dev-giga"
    "dev-ldn"
  ];
in
{
  config = lib.mkIf config.services.rex.loginServer.enable {
    services.rex.loginServer = {
      extraListen = [ "tailnet://:${toString port}" ];
      accounts.kradalby.principals = lib.mkAfter [ "tailscale:tag:dev" ];
    };

    networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ port ];

    home-manager.users.kradalby.xdg.configFile."rex/init.lua".text = lib.concatMapStrings (peer: ''
      rex.host({ label = "${peer}", endpoint = "http://${peer}.dalby.ts.net:${toString port}" })
    '') peers;
  };
}

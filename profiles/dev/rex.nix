# Dev boxes drive each other's Rex: a full shell as kradalby, both ways.
# The tailnet policy (infrastructure/tailscale) decides which boxes connect:
# dev.oracfurt has tag:dev too, and is not one of them.
{ config, lib, ... }:
let
  rex = import ../../metadata/rex.nix;
in
{
  imports = [ ./rex-hosts.nix ];

  config = lib.mkIf config.services.rex.loginServer.enable {
    # The host's one Rex, from common/rex.nix. This adds a way in to the
    # kradalby account, not a second server or user.
    services.rex.loginServer = {
      extraListen = [ "tailnet://:${toString rex.port}" ];
      accounts.kradalby.principals = lib.mkAfter [
        "tailscale:tag:dev"
        # One way: a dev box never gets into deploy.giga.
        "tailscale:tag:deploy"
      ];
    };

    networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ rex.port ];
  };
}

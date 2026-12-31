# Dev boxes drive each other's Rex: a full shell as kradalby, both ways.
# The tailnet policy (infrastructure/tailscale) decides which boxes connect:
# dev.oracfurt has tag:dev too, and is not one of them.
{ config, lib, ... }:
let
  rex = import ../../metadata/rex.nix;
  self = "${config.networking.hostName}-${lib.head (lib.splitString "." config.networking.domain)}";
in
{
  config = lib.mkIf config.services.rex.loginServer.enable {
    # The host's one Rex, from common/rex.nix. This adds a way in to the
    # kradalby account, not a second server or user.
    services.rex.loginServer = {
      extraListen = [ "tailnet://:${toString rex.port}" ];
      accounts.kradalby.principals = lib.mkAfter [ "tailscale:tag:dev" ];
    };

    networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ rex.port ];

    home-manager.users.kradalby = {
      xdg.configFile."rex/init.lua".text = rex.config self;

      # /rex-handover copies briefs here from the other box, and `rex cp` does
      # not create directories.
      systemd.user.tmpfiles.rules = [ "d %C/handover 0755 - - -" ];
    };
  };
}

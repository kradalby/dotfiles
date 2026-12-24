{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.tailremote;
in
{
  options.services.tailremote = {
    enable = lib.mkEnableOption "TailRemote, a remote desktop host for Wayland sessions viewed in a browser";
    package = lib.mkPackageOption pkgs "tailremote" { };
    port = lib.mkOption {
      type = lib.types.port;
      default = 7442;
      description = "Loopback HTTP port. The caller publishes it with the host's Tailscale Serve.";
    };
    httpsPort = lib.mkOption {
      type = lib.types.port;
      default = 7443;
      description = "Port Tailscale Serve publishes it on. Requests for any other are refused.";
    };
  };

  config = lib.mkIf cfg.enable {
    # Video goes straight to the viewer over UDP, from a port the kernel picks.
    networking.firewall.interfaces.tailscale0.allowedUDPPortRanges = [
      {
        from = 32768;
        to = 60999;
      }
    ];

    systemd.user.services.tailremote = {
      description = "TailRemote host";
      partOf = [ "graphical-session.target" ];
      after = [ "graphical-session.target" ];
      wantedBy = [ "graphical-session.target" ];
      # Displays are listed with swaymsg.
      path = [ pkgs.sway ];
      serviceConfig = {
        # Never --direct: it serves plain HTTP on every interface.
        ExecStart = lib.escapeShellArgs [
          (lib.getExe cfg.package)
          "up"
          "--no-serve"
          "--port"
          (toString cfg.port)
          "--https-port"
          (toString cfg.httpsPort)
        ];
        Restart = "always";
        RestartSec = 5;
        NoNewPrivileges = true;
      };
    };
  };
}

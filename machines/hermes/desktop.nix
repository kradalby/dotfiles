{ config, pkgs, ... }:
{
  # One persistent X session, logged in as hermes, that Hermes drives and a
  # human watches or takes over over VNC. Nothing may lock, blank or suspend it.
  services.xserver = {
    enable = true;
    desktopManager.xfce = {
      enable = true;
      enableScreensaver = false;
    };
    resolutions = [
      {
        x = 1920;
        y = 1080;
      }
    ];
    # Times of 0 turn off X's own blanking and DPMS.
    serverFlagsSection = ''
      Option "BlankTime" "0"
      Option "StandbyTime" "0"
      Option "SuspendTime" "0"
      Option "OffTime" "0"
    '';
  };

  # With a timeout the greeter does the autologin, so a logout or crashed
  # session logs straight back in instead of waiting at a password prompt.
  services.xserver.displayManager.lightdm.autoLogin.timeout = 5;

  services.displayManager = {
    defaultSession = "xfce";
    autoLogin = {
      enable = true;
      user = "hermes";
    };
  };

  # Drops xfce4-power-manager from the XFCE set, and with it its blanking.
  powerManagement.enable = false;
  systemd.targets = {
    sleep.enable = false;
    suspend.enable = false;
    hibernate.enable = false;
    hybrid-sleep.enable = false;
  };

  age.secrets.hermes-vnc = {
    file = ../../secrets/hermes-vnc.age;
    owner = "hermes";
  };

  home-manager.users.hermes.systemd.user.services.x11vnc = {
    Unit = {
      Description = "VNC server sharing the hermes X session";
      PartOf = [ "graphical-session.target" ];
      After = [ "graphical-session.target" ];
    };
    Install.WantedBy = [ "graphical-session.target" ];
    Service = {
      # Loopback only: Tailscale Serve is the sole way in. The password is
      # only for macOS Screen Sharing, which refuses no-auth servers.
      # -xrandr follows resolution changes made inside the session.
      ExecStart = "${pkgs.x11vnc}/bin/x11vnc -display :0 -localhost -rfbport 5900 -passwdfile ${config.age.secrets.hermes-vnc.path} -forever -shared -xrandr newfbsize";
      Restart = "always";
      RestartSec = 5;
    };
  };
}

{ config, pkgs, ... }:
let
  vncPort = 5900;

  # Password-only, the one scheme Screen Sharing and RDM both handle. The
  # others carry a username, and wayvnc then refuses any but an empty one.
  wayvnc = pkgs.wayvnc.override {
    neatvnc = pkgs.neatvnc.overrideAttrs (old: {
      postPatch = (old.postPatch or "") + ''
        substituteInPlace src/server.c \
          --replace-fail 'ADD_SECURITY_TYPE(RFB_SECURITY_TYPE_RSA_AES256);' "" \
          --replace-fail 'ADD_SECURITY_TYPE(RFB_SECURITY_TYPE_RSA_AES);' "" \
          --replace-fail 'ADD_SECURITY_TYPE(RFB_SECURITY_TYPE_APPLE_DH);' ""
      '';
    });
  };
in
{
  # One persistent headless Sway session as hermes, that Hermes drives and a
  # human watches or takes over, over VNC or TailRemote. There is no GPU, and
  # nothing here locks, blanks or suspends it.
  systemd.targets = {
    sleep.enable = false;
    suspend.enable = false;
    hibernate.enable = false;
    hybrid-sleep.enable = false;
  };

  fonts.enableDefaultPackages = true;

  # H.264 in a browser; the good way in on a slow link.
  services.tailremote.enable = true;

  # Straight on tailscale0, not through Serve: the proxy hides the client's
  # link behind loopback, and seconds of stale frames pile up in its buffers.
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ vncPort ];
  # Caps what the kernel queues per socket, for the same reason.
  boot.kernel.sysctl."net.ipv4.tcp_notsent_lowat" = 131072;

  age.secrets.hermes-vnc = {
    file = ../../secrets/hermes-vnc.age;
    owner = "hermes";
  };

  home-manager.users.hermes = {
    wayland.windowManager.sway = {
      enable = true;
      config = null;
      extraConfig = ''
        output HEADLESS-1 mode 1680x1050@60Hz
        workspace_layout tabbed
        hide_edge_borders --i3 smart
      '';
    };

    # No display manager: the user lingers, so this starts at boot. Sway's
    # Home Manager config then raises graphical-session.target.
    systemd.user.services.sway = {
      Unit.Description = "Headless Sway session";
      Install.WantedBy = [ "default.target" ];
      Service = {
        Environment = [
          "WLR_BACKENDS=headless"
          "WLR_RENDERER=pixman"
          "WLR_LIBINPUT_NO_DEVICES=1"
          "XDG_SESSION_TYPE=wayland"
          "XDG_CURRENT_DESKTOP=sway"
        ];
        ExecStart = "${pkgs.sway}/bin/sway";
        # Else the target outlives a crashed Sway, and its units keep talking
        # to the dead one.
        ExecStopPost = "${pkgs.systemd}/bin/systemctl --user stop sway-session.target graphical-session.target";
        Restart = "always";
        RestartSec = 5;
      };
    };

    systemd.user.services.wayvnc = {
      Unit = {
        Description = "VNC server for the hermes Sway session";
        PartOf = [ "graphical-session.target" ];
        After = [ "graphical-session.target" ];
      };
      Install.WantedBy = [ "graphical-session.target" ];
      Service = {
        RuntimeDirectory = "wayvnc";
        RuntimeDirectoryMode = "0700";
        # The password scheme is weak; Tailscale encrypts the connection and
        # its policy decides who gets here.
        ExecStartPre = pkgs.writeShellScript "wayvnc-config" ''
          umask 077
          {
            echo enable_auth=true
            echo relax_encryption=true
            echo allow_broken_crypto=true
            printf 'password=%s\n' "$(${pkgs.coreutils}/bin/head -n1 ${config.age.secrets.hermes-vnc.path})"
          } >"$RUNTIME_DIRECTORY/config"
        '';
        ExecStart = "${wayvnc}/bin/wayvnc --config=%t/wayvnc/config :: ${toString vncPort}";
        Restart = "always";
        RestartSec = 5;
      };
    };
  };
}

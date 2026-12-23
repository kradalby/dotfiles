# aspargesgaarden.no, the production node, apart from the beta on core.oracldn:
# own data, own tailnet identity. GitHub Pages is the public site, so there is
# no gw vhost; the admin works over the tailnet.
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.asparges;
  tskey = ../../secrets/asparges-giga-tskey.age;
in
{
  imports = [ ../../common/litestream.nix ];

  # Inert until the join key exists (infrastructure
  # tailscale/authkey_asparges_giga.tf).
  config = lib.mkIf (builtins.pathExists tskey) {
    my.web.stateful.asparges = [
      "asparges.db"
      "image.key"
    ];

    age.secrets.asparges-tskey.file = tskey;

    services.asparges = {
      enable = true;
      # The offline Elm packages need the compiler from the upstream package set.
      package = inputs.asparges.packages.${pkgs.stdenv.hostPlatform.system}.default;
      hostname = "asparges";
      baseURL = "https://aspargesgaarden.no";
      # Loopback until the public name moves here.
      listenAddr = "127.0.0.1:63464";
      # Off, an edit would announce pages to search engines that GitHub Pages
      # still serves.
      noindex = true;
      tailscaleKeyPath = config.age.secrets.asparges-tskey.path;
      # The farm's booking calendar, public; read every 5 minutes.
      calendarURL = "https://calendar.google.com/calendar/ical/klatrerosen.no_hgf7kiksq8hrmilogq5nd6f4rs%40group.calendar.google.com/public/basic.ics";
    };

    systemd.services.asparges = {
      # Without its data it would begin empty, as a new site.
      unitConfig = {
        AssertPathIsMountPoint = cfg.dataDir;
        AssertPathExists = [
          "${cfg.dataDir}/asparges.db"
          "${cfg.dataDir}/image.key"
        ];
      };
      # This guest has 4 GiB, and ZFS and other apps want theirs.
      serviceConfig.MemoryMax = "1536M";
    };

    my.litestream = {
      # The domain, giga.fap.no, is every core.giga guest's.
      location = "web-giga";
      databases = [
        {
          name = "asparges.db";
          path = "${cfg.dataDir}/asparges.db";
        }
      ];
    };
    users.users.litestream.extraGroups = [ cfg.group ];
    systemd.services.litestream = {
      # Only beside a running asparges, which refuses a wrong or unmounted
      # state directory, and only once it answers: then it owns the files.
      requires = [ "asparges.service" ];
      after = [ "asparges.service" ];
      serviceConfig = {
        UMask = "0007";
        ExecStartPre = "${lib.getExe pkgs.curl} -s -o /dev/null --retry 60 --retry-delay 1 --retry-connrefused http://${cfg.listenAddr}/";
      };
    };
    # Scraped by core.oracldn over the tailnet.
    networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 54909 ];
  };
}

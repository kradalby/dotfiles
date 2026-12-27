# aspargesgaarden.no, the production node, apart from the beta on core.oracldn:
# own data, own tailnet identity. gw.giga proxies the public site; the admin
# works over the tailnet.
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.asparges;
in
{
  imports = [ ../../common/litestream.nix ];

  config = {
    my.web.stateful.asparges = [
      "asparges.db"
      "image.key"
      # The join key is single-use, so a restore needs the identity.
      "tsnet/tailscaled.state"
    ];

    # tag:asparges key from infrastructure/tailscale (authkey_asparges_giga.tf).
    # Root-only; the module reads it via LoadCredential.
    age.secrets.asparges-tskey.file = ../../secrets/asparges-giga-tskey.age;
    age.secrets.asparges-giga-caldav.file = ../../secrets/asparges-giga-caldav.age;

    services.asparges = {
      enable = true;
      # The offline Elm packages need the compiler from the upstream package set.
      package = inputs.asparges.packages.${pkgs.stdenv.hostPlatform.system}.default;
      hostname = "asparges";
      baseURL = "https://aspargesgaarden.no";
      # The firewall admits gw only (appPorts).
      listenAddr = "0.0.0.0:63464";
      umamiSiteId = (import ../../metadata/umami.nix).asparges.id;
      tailscaleKeyPath = config.age.secrets.asparges-tskey.path;
      caldavFile = config.age.secrets.asparges-giga-caldav.path;
    };

    systemd.services.asparges = {
      # Without its data it would begin empty, as a new site.
      unitConfig = {
        AssertPathIsMountPoint = cfg.dataDir;
        AssertFileNotEmpty = [
          "${cfg.dataDir}/asparges.db"
          "${cfg.dataDir}/image.key"
        ];
      };
      # Stalwart admits this guest's IPv6 address. IPv4 reaches it from the shared gateway.
      serviceConfig.IPAddressDeny = [ "185.243.216.96/32" ];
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
      # After asparges answers: then it owns the files. Neither waits for it for
      # good, or its outage would stop the replicas of the other apps.
      wants = [ "asparges.service" ];
      after = [ "asparges.service" ];
      serviceConfig = {
        UMask = "0007";
        ExecStartPre = [
          "-${lib.getExe pkgs.curl} -s -o /dev/null --max-time 2 --retry 60 --retry-delay 1 --retry-max-time 60 --retry-connrefused http://127.0.0.1:63464/"
          # Litestream makes an empty file a valid database, and the app would
          # then begin again in it. Out of the way, the app refuses to start and
          # the other replica goes on.
          "${pkgs.writeShellScript "litestream-set-aside-empty" ''
            for db in ${lib.escapeShellArgs (map (db: db.path) config.my.litestream.databases)}; do
              if [ -e "$db" ] && [ ! -s "$db" ]; then
                echo "$db is empty, moving it to $db.empty" >&2
                mv -f "$db" "$db.empty" || exit 1
              fi
            done
          ''}"
        ];
      };
    };
    # Scraped by core.oracldn over the tailnet.
    networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 54909 ];
  };
}

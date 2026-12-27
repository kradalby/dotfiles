{
  config,
  inputs,
  pkgs,
  ...
}:
let
  cfg = config.services.asparges;
in
{
  # tag:asparges key from infrastructure/tailscale (authkey_asparges.tf).
  # Root-only; the module reads it via LoadCredential.
  age.secrets.asparges-tskey.file = ../../secrets/asparges-tskey.age;
  age.secrets.asparges-caldav.file = ../../secrets/asparges-caldav.age;

  # Beta. Production is a node of its own, with its own data, on web.giga.
  services.asparges = {
    enable = true;
    # The offline Elm packages need the compiler from the upstream package set.
    package = inputs.asparges-beta.packages.${pkgs.stdenv.hostPlatform.system}.default;
    hostname = "asparges-beta";
    baseURL = "https://beta.aspargesgaarden.no";
    listenAddr = "127.0.0.1:63464";
    noindex = true;
    umamiSiteId = (import ../../metadata/umami.nix).asparges-beta.id;
    tailscaleKeyPath = config.age.secrets.asparges-tskey.path;
    caldavFile = config.age.secrets.asparges-caldav.path;
  };

  services.vhost."beta.aspargesgaarden.no".proxyPass = "http://${cfg.listenAddr}";

  # The snapshot opens the db as root; run first, it leaves root-owned
  # -wal/-shm the service and litestream cannot write.
  systemd.services."sqlite-backup-asparges.db".after = [ "asparges.service" ];
}

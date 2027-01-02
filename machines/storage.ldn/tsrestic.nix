# Append-only restic server for /storage/restic, on a tailnet node of its own.
{ config, ... }:
let
  host = repo: {
    tailnet = "home";
    store = "ldn";
    inherit repo;
    # A client can push out what only the counts keep, so `within` is the
    # time there is to notice a break-in.
    keep = {
      within = "30d";
      weekly = 5;
      monthly = 12;
      yearly = 75;
    };
  };
in
{
  # Works once, for the first login.
  age.secrets.tsrestic-ldn-tskey.file = ../../secrets/tsrestic-ldn-tskey.age;

  services.tsrestic = {
    enable = true;
    settings.tailnets.home = {
      hostname = "tsrestic-ldn";
      cap = "kradalby.no/cap/tsrestic";
      ops = true;
      # Each host's repository is already a folder there.
      stores.ldn.path = "/storage/restic";
    };
    authKeyFiles.home = config.age.secrets.tsrestic-ldn-tskey.path;

    prune = {
      # Test repository, which monitoring reads. No host's data.
      probe = {
        tailnet = "home";
        store = "ldn";
        repo = "probe";
        keep.within = "7d";
      };
      hermes = host "hermes.fap.no";
    };
  };

  # The host has less memory than the default allows.
  systemd.services.tsrestic.serviceConfig.MemoryMax = "2G";
}

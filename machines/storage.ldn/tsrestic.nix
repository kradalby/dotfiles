# Append-only restic server for /storage/restic, on a tailnet node of its own.
{ config, ... }:
{
  # Works once, for the first login.
  age.secrets.tsrestic-ldn-tskey.file = ../../secrets/tsrestic-ldn-tskey.age;

  services.tsrestic = {
    enable = true;
    settings.tailnets.home = {
      # restic-ldn is the name of the rest-server.
      hostname = "tsrestic-ldn";
      cap = "kradalby.no/cap/tsrestic";
      ops = true;
      # Each host's repository is already a folder there.
      stores.ldn.path = "/storage/restic";
    };
    authKeyFiles.home = config.age.secrets.tsrestic-ldn-tskey.path;

    # The rest-server on the same files knows no hold: while it runs, prune
    # only what none of its clients write.
    prune.probe = {
      tailnet = "home";
      store = "ldn";
      repo = "probe";
      keep.within = "7d";
    };
  };

  # The host has less memory than the default allows.
  systemd.services.tsrestic.serviceConfig.MemoryMax = "2G";
}

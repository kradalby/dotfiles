# Append-only restic server for /storage/restic, on a tailnet node of its own.
{ config, ... }:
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

    # Test repository, which monitoring reads. No host's data.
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

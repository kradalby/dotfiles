# Append-only restic server for Jottacloud, on a tailnet node of its own. The
# relay on core.tjoda (restic-jotta.nix) serves the same folders.
{ config, ... }:
{
  # Both work once, for the first login.
  age.secrets.tsrestic-giga-tskey.file = ../../secrets/tsrestic-giga-tskey.age;
  age.secrets.tsrestic-giga-jotta.file = ../../secrets/tsrestic-giga-jotta.age;

  services.tsrestic = {
    enable = true;
    settings = {
      # Never back up, copy or roll back /var/lib/tsrestic: Jotta ends a login that is used twice.
      rclone_config = "/var/lib/tsrestic/rclone.conf";
      tailnets.home = {
        hostname = "restic-giga";
        cap = "kradalby.no/cap/tsrestic";
        ops = true;
        # The root, because each host's repository is already a folder there.
        stores.jotta.rclone = "Jotta:";
      };
    };
    authKeyFiles.home = config.age.secrets.tsrestic-giga-tskey.path;
    loginTokenFiles.Jotta = config.age.secrets.tsrestic-giga-jotta.path;

    # For acceptance tests (./README.md); no host's data.
    prune.probe = {
      tailnet = "home";
      store = "jotta";
      repo = "probe";
      keep.within = "7d";
    };
  };

  # The path of a secret never changes, so a new token would not restart it.
  systemd.services.tsrestic.restartTriggers = [ config.age.secrets.tsrestic-giga-jotta.file ];
}

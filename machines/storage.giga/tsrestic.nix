# Append-only restic server for Jottacloud, on a tailnet node of its own.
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

    prune = {
      # Test repository, which monitoring reads. No host's data.
      probe = {
        tailnet = "home";
        store = "jotta";
        repo = "probe";
        keep.within = "7d";
      };
      home-ldn = {
        tailnet = "home";
        store = "jotta";
        repo = "bd1468c246bc9f509f8f423c32e86811";
        # A client can push out what only the counts keep, so `within` is the
        # time there is to notice a break-in.
        keep = {
          within = "30d";
          weekly = 5;
          monthly = 12;
          yearly = 75;
        };
      };
    };
  };

  # The path of a secret never changes, so a new token would not restart it.
  systemd.services.tsrestic.restartTriggers = [ config.age.secrets.tsrestic-giga-jotta.file ];
}

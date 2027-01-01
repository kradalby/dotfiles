# Append-only restic server for Jottacloud, on a tailnet node of its own.
{ config, ... }:
let
  host = repo: {
    tailnet = "home";
    store = "jotta";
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
      core-oracldn = host "f553137cb49962eeb9f01cb958dfcf95";
      deploy-giga = host "b4af3099e21de22948628bd6f7fdba94";
      dev-giga = host "d285c069cc970daa5bea235e39bbfddb";
      dev-ldn = host "24265df668ee1063b968320aa77677cf";
      dev-oracfurt = host "531e044d80bba9c63ec9d1ff2dd12c96";
      headscale-giga = host "65cbc9395de1f7abf63f68ad38a1e99e";
      hermes = host "96acf897aca29ea8856042e67193812f";
      home-ldn = host "bd1468c246bc9f509f8f423c32e86811";
      # Mail its owner deleted leaves the backups too, after 90 days.
      mail-giga = {
        tailnet = "home";
        store = "jotta";
        repo = "72ce7253189662a50681294b2094af9a";
        keep = {
          within = "7d";
          within-daily = "30d";
          within-weekly = "90d";
        };
      };
      web-giga = host "f1f8b75c3b6ece18356a57852e3feb46";
    };
  };

  # The path of a secret never changes, so a new token would not restart it.
  systemd.services.tsrestic.restartTriggers = [ config.age.secrets.tsrestic-giga-jotta.file ];
}

let
  mkJob = site: {
    enable = true;
    inherit site;
    secret = "restic-mail-giga-token";
    snapshots."rpool/data/stalwart" = [ "db/CURRENT" ];
    # Mail its owner deleted leaves the backups too, after 90 days.
    pruneOpts = [
      "--keep-within-hourly 2d"
      "--keep-within-daily 30d"
      "--keep-within-weekly 90d"
    ];
  };
in
{
  services.restic.jobs = {
    tjoda = mkJob "tjoda";
    ldn = mkJob "ldn";
    # Opaque repo name on Jotta: nothing host-identifying at the provider.
    jotta = mkJob "jotta" // {
      targetHost = "72ce7253189662a50681294b2094af9a";
      # Jotta egress is paid/slow: metadata only, monthly.
      check = {
        args = [ ];
        interval = "monthly";
      };
    };
  };
}

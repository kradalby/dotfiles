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
    # Through tsrestic on storage.ldn, which refuses to delete. No prune until
    # the rest-server on the same files is off: it knows no hold.
    ldn = mkJob "ldn" // {
      repository = "rest:http://tsrestic-ldn.dalby.ts.net/ldn/mail.giga.fap.no/";
      pruneOpts = [ ];
    };
    # Through tsrestic on storage.giga, which refuses to delete: it prunes by its
    # own rules when this host asks. Opaque repo name: nothing host-identifying
    # at the provider.
    jotta = mkJob "jotta" // {
      repository = "rest:http://restic-giga.dalby.ts.net/jotta/72ce7253189662a50681294b2094af9a/";
      pruneOpts = [ ];
      serverPrune = true;
      # Jotta egress is paid/slow: metadata only, monthly.
      check = {
        args = [ ];
        interval = "monthly";
      };
    };
  };
}

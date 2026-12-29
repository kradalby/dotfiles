{
  # Through tsrestic on storage.giga, which refuses to delete, so it cannot
  # prune from here. Opaque repo name: nothing host-identifying at the provider.
  services.restic.jobs.jotta = {
    enable = true;
    repository = "rest:http://restic-giga.dalby.ts.net/jotta/58e7021d53e2678171cbd27eadf356be/";
    pruneOpts = [ ];
    # Away from the full hour: the server limits its connections.
    timerConfig.OnCalendar = "*:30";
    secret = "restic-gigabuilder-token";
    paths = [
      "/root"
      "/etc/nixos"
    ];
    # Jotta egress is paid/slow: verify metadata only, monthly. (Same as the
    # other jotta jobs.)
    check = {
      args = [ ];
      interval = "monthly";
    };
  };
}

let
  mkJob = site: minute: {
    enable = true;
    inherit site;
    secret = "restic-proton-ldn-token";
    paths = [
      "/var/lib/vandelay"
      # Named too, so a missing archive fails the backup.
      "/var/lib/vandelay/proton.sqlite"
    ];
    # An archive: no snapshot is ever forgotten, so a damaged or emptied file
    # can never push out a good copy.
    pruneOpts = [ ];
    # Not all at once: this guest has too little memory for three restics.
    timerConfig.OnCalendar = "*:${minute}";
  };
in
{
  services.restic.jobs = {
    tjoda = mkJob "tjoda" "05";
    ldn = mkJob "ldn" "25";
    # Opaque repo name on Jotta: nothing host-identifying at the provider.
    jotta = mkJob "jotta" "45" // {
      targetHost = "0a34993f7d8bc0ca467f779ff7889903";
      # Jotta egress is paid/slow: metadata only, monthly.
      check = {
        args = [ ];
        interval = "monthly";
      };
    };
  };
}

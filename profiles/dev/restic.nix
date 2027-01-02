{ config, ... }:
let
  hostname = builtins.replaceStrings [ ".fap.no" "." ] [ "" "-" ] config.networking.fqdn;
  paths = [
    "/home/kradalby"
    "/root"
  ];

  mkJob = site: {
    enable = true;
    inherit site paths;
    secret = "restic-${hostname}-token";
    # A whole live homedir: skip the churn that made every run slow and
    # vanished-file-noisy (exit 3 is also accepted module-wide now).
    extraBackupArgs = [
      "--exclude-caches"
      "--exclude=/home/kradalby/.cache"
      "--exclude=**/.direnv"
      "--exclude=**/node_modules"
    ];
  };
in
{
  assertions = [
    {
      assertion = config.services.restic.jobs.jotta.targetHost != null;
      message = "profiles/dev: set services.restic.jobs.jotta.targetHost to an opaque repo name";
    }
  ];

  services.restic.jobs = {
    tjoda = mkJob "tjoda";
    # Through tsrestic on storage.ldn, which refuses to delete. No prune until
    # the rest-server on the same files is off: it knows no hold.
    ldn = mkJob "ldn" // {
      repository = "rest:http://tsrestic-ldn.dalby.ts.net/ldn/${config.networking.fqdn}/";
      pruneOpts = [ ];
    };
    # Through tsrestic on storage.giga, which refuses to delete: it prunes by its
    # own rules when this host asks. Each host sets targetHost to an opaque repo
    # name, so nothing on the provider side identifies the host.
    jotta = mkJob "jotta" // {
      repository = "rest:http://restic-giga.dalby.ts.net/jotta/${toString config.services.restic.jobs.jotta.targetHost}/";
      pruneOpts = [ ];
      serverPrune = true;
      # Away from the full hour: the server limits its connections.
      timerConfig.OnCalendar = "*:20";
      # Jotta egress is paid/slow: verify metadata only, monthly. The REST
      # repos get the read-data checks.
      check = {
        args = [ ];
        interval = "monthly";
      };
    };
  };
}

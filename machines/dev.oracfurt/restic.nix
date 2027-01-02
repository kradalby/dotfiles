{ pkgs, ... }:
let
  paths = [
    "/etc/nixos"
    # tsidp runs with DynamicUser; /var/lib/tsidp is a symlink whose target
    # is the real state — backing up the symlink stored ~20 bytes.
    "/var/lib/private/tsidp"
    "/var/lib/cook-server"
    # cook-mcp's cook.md login.
    "/var/lib/cook-mcp"
    # Consistent daily dump of the atuin sqlite db (below). litestream handles
    # the live/PITR path to garage; this is the offsite snapshot copy — never
    # restic the live db directly (torn snapshot).
    "/var/lib/atuin-backup"
  ];

  mkJob = site: {
    enable = true;
    inherit site paths;
    secret = "restic-dev-oracfurt-token";
  };
in
{
  # Atomic sqlite copy for restic. sqlite3 .backup is safe against the live db.
  # StateDirectory creates /var/lib/atuin-backup owned by atuin (/var/lib is
  # root-only, so the service can't mkdir it itself).
  systemd.services.atuin-db-dump = {
    serviceConfig = {
      Type = "oneshot";
      User = "atuin";
      Group = "atuin";
      StateDirectory = "atuin-backup";
    };
    path = [ pkgs.sqlite ];
    # Dump to a temp name and mv: the dump dir is restic-swept hourly, and an
    # in-place .backup could be snapshotted half-written.
    script = ''
      sqlite3 /var/lib/atuin/atuin.db ".backup /var/lib/atuin-backup/.atuin.db.tmp"
      mv /var/lib/atuin-backup/.atuin.db.tmp /var/lib/atuin-backup/atuin.db
    '';
  };
  systemd.timers.atuin-db-dump = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "daily";
      Persistent = true;
    };
  };

  services.restic.jobs = {
    tjoda = mkJob "tjoda";
    # Through tsrestic on storage.ldn, which refuses to delete. No prune until
    # the rest-server on the same files is off: it knows no hold.
    ldn = mkJob "ldn" // {
      repository = "rest:http://tsrestic-ldn.dalby.ts.net/ldn/dev.oracfurt.fap.no/";
      pruneOpts = [ ];
    };
    # Through tsrestic on storage.giga, which refuses to delete: it prunes by its
    # own rules when this host asks. Opaque repo name: nothing host-identifying
    # at the provider.
    jotta = mkJob "jotta" // {
      repository = "rest:http://restic-giga.dalby.ts.net/jotta/531e044d80bba9c63ec9d1ff2dd12c96/";
      pruneOpts = [ ];
      serverPrune = true;
      # Away from the full hour: the server limits its connections.
      timerConfig.OnCalendar = "*:40";
      # Jotta egress is paid/slow: verify metadata only, monthly. The REST
      # repos get the read-data checks.
      check = {
        args = [ ];
        interval = "monthly";
      };
    };
  };
}

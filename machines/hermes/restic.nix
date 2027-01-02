{ lib, ... }:
let
  # The brain: memory, chat history, skills and schedules. Credentials and
  # the browser profile stay out; after a compromise they are re-issued.
  hermesHome = "/home/hermes/.hermes";
  databases = [
    "state"
    "kanban"
    "projects"
  ];
  backupDirectory = "/var/backup/sqlite";
  snapshotUnits = map (db: "sqlite-backup-${db}.service") databases;

  mkJob = site: {
    enable = true;
    inherit site;
    secret = "restic-hermes-token";
    paths = [
      backupDirectory
    ]
    ++ map (d: "${hermesHome}/${d}") [
      "memories"
      "skills"
      "cron"
      "sessions"
    ];
    extraConfig.exclude = [ "${backupDirectory}/.sqlite-backup.*" ];
  };
in
{
  systemd.tmpfiles.rules = [ "d ${backupDirectory} 0750 hermes users -" ];

  # Restore: xz -dc <db>_backup_<timestamp>.db.xz into ~/.hermes/<db>.db while
  # hermes-agent is stopped.
  services.sqlite-backup = lib.genAttrs databases (db: {
    enable = true;
    databasePath = "${hermesHome}/${db}.db";
    backupPath = backupDirectory;
    user = "hermes";
    group = "users";
    # Local archives cover a day; restic keeps the history.
    retention = "1day";
  });

  # Fresh snapshots before each file backup, as on core.oracldn.
  systemd.services =
    lib.genAttrs [ "restic-backups-tjoda" "restic-backups-ldn" "restic-backups-jotta" ]
      (_: {
        requires = snapshotUnits;
        after = snapshotUnits;
      });

  services.restic.jobs = {
    tjoda = mkJob "tjoda";
    # Through tsrestic on storage.ldn, which refuses to delete. No prune until
    # the rest-server on the same files is off: it knows no hold.
    ldn = mkJob "ldn" // {
      repository = "rest:http://tsrestic-ldn.dalby.ts.net/ldn/hermes.fap.no/";
      pruneOpts = [ ];
    };
    # Through tsrestic on storage.giga, which refuses to delete: it prunes by its
    # own rules when this host asks. Opaque repo name: nothing host-identifying
    # at the provider.
    jotta = mkJob "jotta" // {
      repository = "rest:http://restic-giga.dalby.ts.net/jotta/96acf897aca29ea8856042e67193812f/";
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

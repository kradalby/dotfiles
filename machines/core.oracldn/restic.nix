{ config, lib, ... }:
let
  freshRSSState = config.containers.freshrss.config.services.freshrss.dataDir;
  databases = config.my.litestream.databases ++ [
    {
      name = "freshrss";
      path = "${freshRSSState}/users/${config.containers.freshrss.config.services.freshrss.defaultUser}/db.sqlite";
    }
  ];
  backupDirectory = "/var/backup/sqlite";
  snapshotUnits = map (db: "sqlite-backup-${db.name}.service") databases;
  liveDatabaseFiles = lib.concatMap (db: [
    db.path
    "${db.path}-wal"
    "${db.path}-shm"
    "${db.path}-journal"
  ]) databases;
  paths = [
    "/etc/nixos"
    # uptime-kuma runs without DynamicUser; the /var/lib/private path was a
    # stale symlink target that backed up nothing.
    "/var/lib/uptime-kuma"
    # headscale's sqlite is otherwise only replicated via litestream; keep a
    # second, independent copy in restic.
    "/var/lib/headscale"
    config.services.golink.dataDir
    # Picnic login session; DynamicUser keeps the real dir under private/.
    "/var/lib/private/picnic-mcp"
    # MCPHub uploads and skills; its database rides the postgres dump.
    "/var/lib/private/mcphub"
    config.services.postgresqlBackup.location
    config.services.grafana.dataDir
    # Built image sizes included on purpose: a restore needs no rebuild.
    config.services.asparges.dataDir
    freshRSSState
    backupDirectory
  ];

  mkJob = site: {
    enable = true;
    inherit site paths;
    secret = "restic-core-oracldn-token";
    extraConfig.exclude = liveDatabaseFiles ++ [
      "${freshRSSState}/cache"
      "${backupDirectory}/.sqlite-backup.*"
      # Work files, and litestream's shadow WAL beside the db.
      "${config.services.asparges.dataDir}/tmp"
      "${config.services.asparges.dataDir}/.asparges.db-litestream"
    ];
  };
in
{
  # Require fresh snapshots before each file backup, including first boot.
  # Failed producer timers must not leave file backups accepting stale archives.
  # Concurrent starts share the systemd job; later runs create a fresh snapshot.
  # Restore the chosen <db.name>_backup_<timestamp>.db.xz with xz -dc into
  # db.path while its service is stopped, then restore the service ownership.
  services.sqlite-backup = lib.listToAttrs (
    map (
      db:
      lib.nameValuePair db.name {
        enable = true;
        databasePath = db.path;
        backupPath = backupDirectory;
        user = "root";
        group = "root";
        # Keep one day's hourly archives locally; Restic keeps long-term history.
        retention = "1day";
      }
    ) databases
  );

  systemd.services =
    lib.genAttrs [ "restic-backups-tjoda" "restic-backups-ldn" "restic-backups-jotta" ]
      (_: {
        requires = snapshotUnits;
        after = snapshotUnits;
      });

  services.restic.jobs = {
    tjoda = mkJob "tjoda";
    ldn = mkJob "ldn";
    # Through tsrestic on storage.giga, which refuses to delete: it prunes by its
    # own rules when this host asks. Opaque repo name: nothing host-identifying
    # at the provider.
    jotta = mkJob "jotta" // {
      repository = "rest:http://restic-giga.dalby.ts.net/jotta/f553137cb49962eeb9f01cb958dfcf95/";
      pruneOpts = [ ];
      serverPrune = true;
      # Jotta egress is paid/slow: verify metadata only, monthly. The REST
      # repos get the read-data checks.
      check = {
        args = [ ];
        interval = "monthly";
      };
    };
  };
}

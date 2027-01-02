# State of the apps on this host: one hand-made dataset each (./README.md),
# snapshotted by sanoid. Restic reads the newest snapshot, never the live
# dataset (../../common/incus-zfs.nix), so a database and its WAL match.
{
  config,
  lib,
  ...
}:
let
  inherit (config.my.web) stateful;
  apps = lib.attrNames stateful;

  mkJob = site: {
    enable = true;
    inherit site;
    secret = "restic-web-giga-token";
    snapshots = lib.mapAttrs' (app: lib.nameValuePair "rpool/data/${app}") stateful;
    # Litestream's work directory beside each database, and asparges' scratch.
    # No wider: the files site may hold any name.
    extraConfig.exclude = [
      "/run/backup/${site}/asparges/tmp"
    ]
    ++ lib.concatLists (
      lib.mapAttrsToList (
        app: files:
        map (file: "/run/backup/${site}/${app}/.${file}-litestream") (
          lib.filter (lib.hasSuffix ".db") files
        )
      ) stateful
    );
  };
in
{
  imports = [ ../../common/sanoid-exporter.nix ];

  options.my.web.stateful = lib.mkOption {
    type = lib.types.attrsOf (lib.types.nonEmptyListOf lib.types.str);
    default = { };
    example = {
      leidenquiz = [ "quiz.db" ];
    };
    description = ''
      Apps with state in /var/lib/<app>, on the dataset rpool/data/<app>, each
      with the files a snapshot must hold for its backup to count.
    '';
  };

  config = lib.mkIf (stateful != { }) {
    # nofail: boot goes on without one. The app must refuse to start then
    # (AssertPathIsMountPoint), or it begins again with no data.
    fileSystems = lib.listToAttrs (
      map (
        app:
        lib.nameValuePair "/var/lib/${app}" {
          device = "rpool/data/${app}";
          fsType = "zfs";
          options = [
            "zfsutil"
            "nofail"
          ];
        }
      ) apps
    );

    services.sanoid = {
      enable = true;
      datasets = lib.genAttrs (map (app: "rpool/data/${app}") apps) (_: {
        hourly = 24;
        daily = 7;
        monthly = 0;
        yearly = 0;
        autosnap = true;
        autoprune = true;
      });
    };

    services.restic.jobs = {
      tjoda = mkJob "tjoda";
      # Through tsrestic on storage.ldn, which refuses to delete. No prune until
      # the rest-server on the same files is off: it knows no hold.
      ldn = mkJob "ldn" // {
        repository = "rest:http://tsrestic-ldn.dalby.ts.net/ldn/web.giga.fap.no/";
        pruneOpts = [ ];
      };
      # Through tsrestic on storage.giga, which refuses to delete: it prunes by its
      # own rules when this host asks. Opaque repo name: nothing host-identifying
      # at the provider.
      jotta = mkJob "jotta" // {
        repository = "rest:http://restic-giga.dalby.ts.net/jotta/f1f8b75c3b6ece18356a57852e3feb46/";
        pruneOpts = [ ];
        serverPrune = true;
        # Jotta egress is paid/slow: metadata only, monthly.
        check = {
          args = [ ];
          interval = "monthly";
        };
      };
    };
  };
}

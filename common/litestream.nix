{
  lib,
  config,
  pkgs,
  ...
}:
with lib;
let
  port = 54909;
  inherit (config.my.litestream) location;
  # While it exists the units and Litestream stay down (litestream.md).
  databases = map (db: db // { fence = "${dirOf db.path}/.fenced"; }) config.my.litestream.databases;
  promotable = lib.filter (db: db.promote != null) databases;
  databasesFile = pkgs.writeText "litestream-databases.json" (builtins.toJSON databases);
  # Off-site, to tjoda's garage; restic covers files. Bucket and key per host, so
  # one host's credential can't touch another's replicas.
  replicate = db: {
    inherit (db) path;
    replica = {
      type = "s3";
      bucket = "litestream-${location}";
      path = db.name;
      endpoint = "http://s3-tjoda.dalby.ts.net:9000";
      region = "garage";
      validation-interval = "24h";
    };
  };
  promotion.options = {
    units = lib.mkOption {
      type = types.nonEmptyListOf types.str;
      description = "Every unit that opens the database, except Litestream. Each must itself refuse to start while .fenced exists beside the database.";
    };
    owner = lib.mkOption {
      type = types.str;
      example = "headscale:headscale";
      description = "user:group of the database and its directory.";
    };
    workDir = lib.mkOption {
      type = types.str;
      description = "Where old databases are set aside: on the database's filesystem, not its own directory, under a parent only root can write. Keep it out of the backups.";
    };
    ready = lib.mkOption {
      type = types.str;
      default = "true";
      description = "Command that succeeds once the started units answer.";
    };
    check = lib.mkOption {
      type = types.nullOr types.path;
      default = null;
      description = "Executable that can refuse a promotion before anything changes. It gets, and must validate, the flags litestream-promote does not know.";
    };
  };
in
{
  options.my.litestream = {
    databases = lib.mkOption {
      default = [ ];
      type = types.listOf (
        types.submodule {
          options = {
            name = lib.mkOption {
              type = types.str;
              description = "Path of the replica in the bucket, and the name the restore and promote commands take. No slash: they name directories after it.";
            };
            path = lib.mkOption { type = types.str; };
            summary = lib.mkOption {
              type = types.str;
              default = "";
              description = "SQL whose result litestream-restore shows; it fails the restore of a database without the tables it names.";
            };
            promote = lib.mkOption {
              type = types.nullOr (types.submodule promotion);
              default = null;
              description = "How litestream-promote puts a restored file live (litestream.md). Unset, it refuses.";
            };
          };
        }
      );
    };

    location = lib.mkOption {
      type = types.str;
      default = lib.elemAt (lib.splitString "." config.networking.domain) 0;
      defaultText = "first label of networking.domain";
      description = "Suffix of the bucket and the agenix secret. Set it where several hosts share a domain.";
    };
  };

  config = lib.mkIf (config.my.litestream.databases != [ ]) {
    assertions = [
      {
        assertion =
          lib.allUnique (map (db: db.name) databases) && !lib.any (db: lib.hasInfix "/" db.name) databases;
        message = "my.litestream.databases: names must be unique and without a slash.";
      }
      {
        assertion = lib.allUnique (map (db: db.fence) promotable);
        message = "my.litestream.databases: two databases with `promote` in one directory would share a fence.";
      }
      {
        assertion = lib.all (db: db.promote.workDir != dirOf db.path) promotable;
        message = "my.litestream.databases: promote.workDir cannot be the database's own directory.";
      }
    ];

    age.secrets.litestream = {
      file = ../secrets + "/litestream-${location}.age";
    };

    services.litestream = {
      enable = true;
      environmentFile = config.age.secrets.litestream.path;
      settings = {
        addr = ":${toString port}";
        dbs = builtins.map replicate config.my.litestream.databases;
      };
    };

    # A fenced database may be an incoherent set, and this would ship it.
    systemd.services.litestream = lib.mkIf (promotable != [ ]) {
      serviceConfig.ExecStartPre = [
        # As root (+): to the litestream user a directory it cannot enter
        # looks like one without a fence.
        "+${pkgs.writeShellScript "litestream-fence-check" ''
          for f in ${lib.escapeShellArgs (map (db: db.fence) promotable)}; do
            if [ -e "$f" ]; then echo "$f exists, held by: $(cat "$f"). Not starting." >&2; exit 1; fi
          done
        ''}"
      ];
    };

    environment.systemPackages = [
      (pkgs.writeShellApplication {
        name = "litestream-restore";
        runtimeInputs = [
          config.services.litestream.package
          config.systemd.package
          pkgs.coreutils
          pkgs.gnugrep
          pkgs.jq
          pkgs.sqlite
        ];
        runtimeEnv = {
          DATABASES = databasesFile;
          SECRET_ENV = config.age.secrets.litestream.path;
          # Without it logs go to stdout, where -json prints its result. Not in
          # the service's config: that would restart Litestream everywhere.
          LITESTREAM_YML = (pkgs.formats.yaml { }).generate "litestream-restore.yml" (
            lib.recursiveUpdate config.services.litestream.settings { logging.stderr = true; }
          );
        };
        text = builtins.readFile ./litestream-restore.sh;
      })
      (pkgs.writeShellApplication {
        name = "litestream-promote";
        runtimeInputs = [
          config.systemd.package
          pkgs.coreutils
          pkgs.jq
          pkgs.util-linux
        ];
        runtimeEnv.DATABASES = databasesFile;
        text = builtins.readFile ./litestream-promote.sh;
      })
    ];

    # Replication that can't restore is not a backup. The stamp is what
    # LitestreamRestoreStale alerts on.
    systemd.services.litestream-restore-test = {
      description = "litestream restore verification";
      # bare mktemp/mv/rm/grep in the script; systemd's default PATH has none
      path = [
        pkgs.coreutils
        pkgs.gnugrep
      ];
      serviceConfig = {
        Type = "oneshot";
        EnvironmentFile = config.age.secrets.litestream.path;
        PrivateTmp = true;
      };
      script = ''
        set -euo pipefail
        ok=1
      ''
      + lib.concatMapStrings (db: ''
        out=$(mktemp -d)
        if ! { ${pkgs.litestream}/bin/litestream restore -config /etc/litestream.yml -o "$out/restored.db" "${db.path}" \
               && ${pkgs.sqlite}/bin/sqlite3 -batch -init /dev/null "$out/restored.db" 'PRAGMA integrity_check;' | grep -qx ok; }; then
          ok=0
        fi
        rm -rf "$out"
      '') config.my.litestream.databases
      + ''
        d=/var/lib/prometheus-node-exporter-textfile
        if [ "$ok" = 1 ]; then
          printf 'litestream_restore_test_last_success_seconds %s\n' "$(date +%s)" >"$d/.lrt.$$"
          mv "$d/.lrt.$$" "$d/litestream-restore-test.prom"  # atomic for the collector
        fi
        [ "$ok" = 1 ]
      '';
    };

    systemd.timers.litestream-restore-test = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "weekly";
        Persistent = true;
        RandomizedDelaySec = "1h";
      };
    };
  };
}

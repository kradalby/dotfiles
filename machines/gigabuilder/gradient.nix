# Gradient, the CI for private repos. Design: gradient.md.
#
# Off until a person has made its secrets, and without GitHub until the App
# exists (gradient-phase1.md, step 2).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  secret = name: ../../secrets/${name}.age;

  # Read by systemd as root and handed to the units as credentials.
  secrets = [
    "gradient-admin-password"
    "gradient-cache-sign-key"
    "gradient-crypt"
    "gradient-jwt"
    "gradient-metrics"
    "gradient-sfiber-ssh-key"
  ];
  appSecrets = [
    "gradient-github-app-pk"
    "gradient-github-app-webhook-secret"
  ];

  # From the App's settings page, and the end of its installation URL.
  app = {
    id = null;
    installationId = null;
  };

  haveAll = lib.all (name: builtins.pathExists (secret name));
  enabled = haveAll secrets;
  appEnabled = enabled && app.id != null && app.installationId != null && haveAll appSecrets;
  path = name: config.age.secrets.${name}.path;

  cfg = config.services.gradient;
  vip = "gradient.dalby.ts.net";
  publicName = "gradient.kradalby.no";
  uiPort = 8480;
  backend = "http://${cfg.listenAddr}:${toString cfg.port}";

  # Replace X-Forwarded-For, never append: Gradient believes the header from
  # loopback, and a client can send one. tailscaled forwards plain TCP, so nginx
  # knows no client address, and everyone on the tailnet shares one sign-in rate
  # limit. An http endpoint would add the address, but on tcp:443 of a VIP it
  # does not terminate TLS (tailscale/tailscale#19724).
  vipLocation = extraConfig: {
    proxyPass = backend;
    recommendedProxySettings = false;
    extraConfig = ''
      proxy_set_header X-Forwarded-For $remote_addr;
    ''
    + extraConfig;
  };

  # The state and the worker must agree on it.
  workerId = "ef6c934b-599c-4a40-9c3e-a6b878e89cf4";

  # Below tsnixcache's first pressure rule (cache.nix), which would otherwise
  # evict fleet paths to make room for ours.
  cacheLimitGiB = 60;
  closureBudgetGiB = 120;

  # tmpfiles waits for the mount, or it would set up the directory below it.
  onVmpool = dataset: {
    device = "vmpool/data/${dataset}";
    fsType = "zfs";
    options = [
      "zfsutil"
      "nofail"
      "x-systemd.before=systemd-tmpfiles-setup.service"
    ];
  };

  # Every task lists its triggers in full: an empty pattern list matches
  # everything, and "!*" matches nothing.
  sfiberTask =
    {
      branches,
      tags,
      concurrency,
      keep,
      without ? [ ],
      exec ? true,
    }:
    {
      project = "sfiber";
      repository = "https://github.com/kradalby/sfiber.git";
      wildcard = [
        "packages.x86_64-linux.*"
        "checks.x86_64-linux.*"
        "devShells.x86_64-linux.*"
        "apps.x86_64-linux.*"
        "nixosConfigurations.*.config.system.build.toplevel"
      ]
      ++ map (name: "!apps.x86_64-linux.${name}") without;
      inherit concurrency;
      keep_evaluations = keep;
      exec_enabled = exec;
      wait_for_workers = true;
      report_status = true;
      git_host_connection = "github-kradalby";
      triggers = [
        {
          type = "reporter_push";
          config = { inherit branches tags; };
        }
      ];
      created_by = "kradalby";
    };

  # Gradient has no metric for these. The queries follow the schema of the
  # pinned commit; read them again on every re-pin.
  textfile = "/var/lib/prometheus-node-exporter-textfile/gradient.prom";
  metrics = pkgs.writeShellApplication {
    name = "gradient-textfile-metrics";
    runtimeInputs = [
      config.nix.package
      config.services.postgresql.package
      pkgs.coreutils
      pkgs.findutils
      pkgs.gawk
      pkgs.util-linux
    ];
    text = ''
      tmp=$(mktemp ${textfile}.XXXXXX)
      trap 'rm -f "$tmp"' EXIT

      # What the roots hold back from the collector, upstream paths included.
      closure=$(
        find ${toString cfg.nixStore.gcrootsDir} -type l -printf '%l\n' |
          while read -r store_path; do
            [ ! -e "$store_path" ] || printf '%s\n' "$store_path"
          done |
          xargs -r nix-store --query --requisites |
          sort -u |
          xargs -r nix-store --query --size |
          awk '{ sum += $1 } END { printf "%.0f", sum }'
      )

      sql() {
        runuser -u postgres -- psql -X -d gradient -v ON_ERROR_STOP=1 -Atc "$1"
      }
      # Status numbers: evaluation 0-4 and 8 are open; exec job 4 is failed and
      # 5 aborted. An aborted deploy of main needs a person as well.
      idle=$(sql "
        SELECT coalesce(max(extract(epoch FROM now() AT TIME ZONE 'utc' - updated_at)), 0)::bigint
        FROM evaluation WHERE status IN (0, 1, 2, 3, 4, 8)")
      blocked=$(sql "SELECT count(*) FROM nar_awaiting_store_path WHERE next_attempt_at IS NULL")
      failed=$(sql "
        SELECT count(*) FROM exec_job j
        JOIN evaluation e ON e.id = j.evaluation
        LEFT JOIN task t ON t.id = e.task
        WHERE j.finished_at > now() AT TIME ZONE 'utc' - interval '1 hour'
          AND (j.status = 4 OR (j.status = 5 AND t.name = 'main'))")

      gauge() {
        printf '# HELP %s %s\n# TYPE %s gauge\n%s %s\n' "$1" "$3" "$1" "$1" "$2"
      }
      {
        gauge gradient_closure_bytes "$closure" \
          "Size of everything the garbage collector roots of Gradient hold."
        gauge gradient_closure_budget_bytes ${toString (closureBudgetGiB * 1024 * 1024 * 1024)} \
          "Planned upper limit of gradient_closure_bytes."
        gauge gradient_cache_limit_bytes ${toString (cacheLimitGiB * 1024 * 1024 * 1024)} \
          "Storage limit of the Gradient cache."
        gauge gradient_open_evaluation_idle_seconds "$idle" \
          "Longest time an open evaluation has not changed its state."
        gauge gradient_nars_blocked "$blocked" \
          "Imports into the Nix store that wait for a person."
        gauge gradient_exec_jobs_failed_last_hour "$failed" \
          "Exec jobs that failed in the last hour, and aborted ones of main."
        gauge gradient_textfile_collected_seconds "$(date +%s)" \
          "Unix time of this collection."
      } >"$tmp"
      chmod 0644 "$tmp"
      mv -f "$tmp" ${textfile}
    '';
  };
in
{
  imports = [ ../../common/sanoid-exporter.nix ];

  config = lib.mkMerge [
    { warnings = lib.optional (!enabled) "gigabuilder: Gradient is off, its secrets do not exist."; }

    (lib.mkIf enabled {
      age.secrets = lib.genAttrs secrets (name: {
        file = secret name;
      });

      services.gradient = {
        enable = true;
        # tailscaled terminates TLS for the VIP, so the URL and the cookies are
        # https although nginx speaks http.
        domain = vip;
        reverseProxy.nginx.enable = false;
        localWorker = true;
        postgres.enable = true;
        storage.backend = "nix-store";
        secrets = {
          cryptFile = path "gradient-crypt";
          jwtFile = path "gradient-jwt";
        };
        metrics.tokenFile = path "gradient-metrics";

        # GitHub sends payloads up to 25 MB.
        http.maxRequestSize = 25 * 1024 * 1024;
        # Quiet database tests run longer than the default allows.
        build.defaultMaxSilentSecs = 3 * 60 * 60;
        cache.maxStorageGb = cacheLimitGiB;
        # What stays is decided by keep_evaluations, not by use: reads through
        # tsnixcache do not count as use here.
        gc.narTtlHours = 24;

        worker = {
          enable = true;
          id = workerId;
          # A cautious start. The pressure test in phase 1 sets the final
          # numbers.
          build = {
            maxConcurrent = 4;
            maxCores = 4;
          };
          eval = {
            maxConcurrent = 1;
            forkWorkers = 4;
            # All evaluation subprocesses together. Above it they leave the
            # pool largest first, so a heavy flake evaluates slower, not never.
            maxMemory = 8 * 1024; # MiB
          };
          nar.maxConcurrentUploads = 4;

          capabilities.exec = true;
          exec = {
            runWithoutVm = true;
            allow = {
              retries = 0;
              timeout = 1800;
              maxSilent = 600;
            };
            defaults.maxSilent = 600;
          };
        };

        state = {
          users.kradalby = {
            # A login name only: this server sends no mail.
            email = "admin@${vip}";
            password_file = path "gradient-admin-password";
            superuser = true;
          };

          projects.sfiber = {
            private_key_file = path "gradient-sfiber-ssh-key";
            created_by = "kradalby";
            teams = [
              {
                team = "server";
                users = false;
                workers = true;
              }
            ];
          };

          caches.sfiber = {
            # Hosts use tsnixcache. Nothing reads this cache from outside.
            public = false;
            signing_key_file = path "gradient-cache-sign-key";
            max_storage_gb = cacheLimitGiB;
            projects = [ "sfiber" ];
            upstream_caches = [
              {
                type = "external";
                display_name = "cache.nixos.org";
                url = "https://cache.nixos.org";
                public_key = "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY=";
                never_copy_to_cache = true;
              }
            ];
            created_by = "kradalby";
          };

          workers.local = {
            worker_id = lib.mkForce workerId;
            enable_exec = true;
          };
        };
      };

      services.postgresql.package = pkgs.postgresql_19;

      fileSystems = {
        "/var/lib/postgresql" = onVmpool "postgresql";
        "/var/lib/gradient" = onVmpool "gradient";
        "/var/lib/gradient/logs" = onVmpool "gradient/logs";
        "/var/lib/gradient-worker" = onVmpool "gradient-worker";
      };

      systemd.services = {
        gradient-server = {
          unitConfig.RequiresMountsFor = [ "/var/lib/gradient/logs" ];
          # systemd sets the owner of the directories listed here only, and the
          # logs are a mount of their own.
          serviceConfig.StateDirectory = lib.mkForce [
            "gradient"
            "gradient/logs"
          ];
        };

        gradient-local-worker-token.unitConfig.RequiresMountsFor = [ "/var/lib/gradient-worker" ];

        gradient-worker = {
          unitConfig.RequiresMountsFor = [ "/var/lib/gradient-worker" ];
          serviceConfig = {
            Slice = "build.slice";
            # Evaluations run as children and die first by design. The worker
            # and its other jobs go on.
            OOMPolicy = "continue";
            OOMScoreAdjust = 200;
          };
        };

        # Exec jobs are branch code on the host itself, without a VM.
        "gradient-host-agent@".serviceConfig = {
          Slice = "build.slice";
          OOMScoreAdjust = 400;
          # Phase 2 replaces this with an nftables rule for the few addresses a
          # deploy job needs. Until then a job opens no connection itself, not
          # even to loopback. It can still ask nix-daemon for a fixed-output
          # derivation, which runs in the daemon's control group on the host
          # network (gradient.md, "Deploy on green").
          IPAddressDeny = "any";
        };

        gradient-textfile-metrics = {
          description = "Export Gradient's store use and stuck work as metrics";
          after = [ "postgresql.target" ];
          serviceConfig = {
            Type = "oneshot";
            ExecStart = lib.getExe metrics;
          };
        };
      };

      systemd.timers.gradient-textfile-metrics = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "10min";
          OnUnitActiveSec = "15min";
        };
      };

      # UI, API and metrics for the VIP. The upstream vhost would listen on
      # wan0, and services.vhost always proxies `/`.
      services.nginx.virtualHosts.${vip} = {
        listen = [
          {
            addr = "127.0.0.1";
            port = uiPort;
          }
        ];
        root = "${cfg.packages.frontend}/share/gradient-frontend";
        locations = {
          "/".tryFiles = "$uri $uri/ /index.html";
          "/api/" =
            vipLocation ''
              client_max_body_size ${toString cfg.http.maxSourceUploadSize};
              proxy_buffering off;
              proxy_request_buffering off;
              proxy_read_timeout 1h;
              proxy_send_timeout 1h;
            ''
            // {
              proxyWebsockets = true;
            };
          "= /metrics" = vipLocation "";
        };
        extraConfig = ''
          access_log /var/log/nginx/${vip}.access.log;
        '';
      };

      services.tailscale.services.gradient.endpoints."tcp:443" =
        "tls-terminated-tcp://127.0.0.1:${toString uiPort}";

      services.prometheus.exporters.postgres = {
        enable = true;
        runAsLocalSuperUser = true;
      };
      networking.firewall.interfaces.tailscale0.allowedTCPPorts = [
        config.services.prometheus.exporters.postgres.port
      ];

      # The dump lands on the other disk than the database.
      services.postgresqlBackup = {
        enable = true;
        databases = [ "gradient" ];
      };
      services.restic.jobs.jotta.paths = [ config.services.postgresqlBackup.location ];

      # Not vmpool/data/gradient itself: a snapshot would keep every staged
      # upload on disk.
      services.sanoid = {
        enable = true;
        # Snapshots pin rewritten WAL and deleted logs. The datasets give them
        # limited room (gradient-phase1.md, step 2), so keep few.
        # Every period is set, or sanoid's template adds daily and monthly ones.
        datasets = lib.genAttrs [ "vmpool/data/postgresql" "vmpool/data/gradient/logs" ] (_: {
          autosnap = true;
          autoprune = true;
          hourly = 24;
          daily = 0;
          monthly = 0;
          yearly = 0;
        });
      };
    })

    (lib.mkIf appEnabled {
      age.secrets = lib.genAttrs appSecrets (name: {
        file = secret name;
      });

      services.gradient = {
        githubApp = {
          enable = true;
          inherit (app) id;
          privateKeyFile = path "gradient-github-app-pk";
          webhookSecretFile = path "gradient-github-app-webhook-secret";
        };

        state = {
          git_host_connections.github-kradalby = {
            owner = "instance";
            git_host_type = "github";
            installation_id = app.installationId;
            account_login = "kradalby";
            created_by = "kradalby";
          };

          # Names, apps and caps are a contract with sfiber
          # (gradient-phase2.md).
          tasks = {
            # Never `auto`: it aborts the older evaluation, and a commit
            # without a finished one can not be released. `all` still aborts one
            # that waits for a worker or the cache (gradient.md, "Tasks per
            # repo").
            main = sfiberTask {
              branches = [ "main" ];
              tags = [ "!*" ];
              concurrency = "all";
              keep = 20;
              without = [ "notify-deployd-preview" ];
            };
            branch = sfiberTask {
              branches = [ "!main" ];
              tags = [ "!*" ];
              concurrency = "auto";
              keep = 30;
            };
            release = sfiberTask {
              branches = [ "!*" ];
              tags = [ "*" ];
              concurrency = "all";
              keep = 20;
              without = [
                "notify-deployd"
                "notify-deployd-preview"
              ];
              exec = false;
            };
          };
        };
      };

      # The only public surface.
      security.acme.certs.${publicName}.domain = publicName;
      services.nginx.virtualHosts.${publicName} = {
        forceSSL = true;
        useACMEHost = publicName;
        locations = {
          "/".return = "404";
          "= /api/v1/hooks/github" = {
            proxyPass = backend;
            extraConfig = ''
              limit_except POST { deny all; }
              client_max_body_size ${toString cfg.http.maxRequestSize};
            '';
          };
        };
        extraConfig = ''
          access_log /var/log/nginx/${publicName}.access.log;
        '';
      };

      # GitHub does not retry a failed delivery, so a push during a reboot would
      # never build.
      systemd.services.gradient-redeliver = {
        description = "Ask GitHub to send failed Gradient webhooks again";
        path = [ pkgs.openssl ];
        environment.GRADIENT_APP_ID = toString app.id;
        serviceConfig = {
          Type = "oneshot";
          # A new attempt is worth it only when the server can take it.
          ExecCondition = "${lib.getExe pkgs.curl} -fsS -o /dev/null --max-time 10 ${backend}/api/v1/health";
          ExecStart = "${lib.getExe pkgs.python3} ${./gradient-redeliver.py}";
          LoadCredential = "app-key:${path "gradient-github-app-pk"}";
          DynamicUser = true;
          ProtectHome = true;
          NoNewPrivileges = true;
          CapabilityBoundingSet = "";
          PrivateDevices = true;
        };
      };
      systemd.timers.gradient-redeliver = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "5min";
          OnUnitActiveSec = "10min";
        };
      };
    })
  ];
}

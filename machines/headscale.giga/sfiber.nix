# The live server is in the sfiber repo (nix/headscale/headscale.nix) and shares
# the OIDC client and the DNS zone with this one: enrol no nodes here.
{
  config,
  pkgs,
  ...
}:
let
  policy = {
    tagOwners = {
      "tag:servers" = [ "kd@sandefjordfiber.no" ];
      "tag:prod" = [ "kd@sandefjordfiber.no" ];
      "tag:monitor" = [ "kd@sandefjordfiber.no" ];
      # The Grafana tailscale-auth proxy on monitor (proxy-to-grafana).
      "tag:grafana" = [ "kd@sandefjordfiber.no" ];
      "tag:services" = [ "kd@sandefjordfiber.no" ];
      "tag:preview" = [ "kd@sandefjordfiber.no" ];
      "tag:fiberdb" = [ "group:admins" ];
      "tag:beta" = [ "group:admins" ];
      "tag:lab" = [ "group:admins" ];

      # Enrol PR guests with an ephemeral key, so retired ones do not accumulate.
      "tag:pr-preview" = [ "group:admins" ];

      # backupd is its own identity rather than a port on main so both the
      # ACL rule and the capability grant can name exactly it.
      "tag:backupd" = [ "group:admins" ];

      # The tailsql read-only DB consoles on main/beta.
      "tag:fiberdbsql" = [ "group:admins" ];

      # Declared only so rules may reference them; the nodes join with forced-tag
      # keys. cache = tsnixcache, tjoda = backup targets, ci = the garnix VM.
      "tag:cache" = [ "kd@sandefjordfiber.no" ];
      "tag:tjoda" = [ "kd@sandefjordfiber.no" ];
      "tag:ci" = [ "kd@sandefjordfiber.no" ];
    };

    groups = {
      "group:admins" = [
        "kd@sandefjordfiber.no"
        "fv@sandefjordfiber.no"
        "okg@sandefjordfiber.no"
      ];

      # Holders of the fiberdb debug grant (statsviz, /metrics,
      # change-password) on the tsnet :9001 listener.
      "group:debuggers" = [ "kd@sandefjordfiber.no" ];
    };

    hosts = {
      "adminnett" = "10.50.0.0/16";
    };

    # What staff may do inside FiberDB is decided by the grants, not here.
    acls = [
      # NEVER REMOVE: the operator always reaches everything, independent of
      # group membership and autogroup semantics — the lockout guard for
      # every future policy change.
      {
        action = "accept";
        src = [ "kd@sandefjordfiber.no" ];
        dst = [ "*:*" ];
      }

      {
        action = "accept";
        src = [ "group:admins" ];
        dst = [
          "tag:fiberdb:*"
          "tag:pr-preview:*"
          "tag:fiberdbsql:*"
          "tag:lab:*"
        ];
      }

      {
        action = "accept";
        src = [ "group:admins" ];
        dst = [ "tag:grafana:80" ];
      }

      {
        action = "accept";
        src = [ "group:admins" ];
        dst = [ "adminnett:*" ];
      }

      # One port per job, never a whole node: that would include fiberdb's tsnet
      # :80, the customer database. ICMP passes with any rule between two nodes,
      # so infra-ping needs none.
      {
        action = "accept";
        src = [ "tag:monitor" ];
        dst = [
          # node-exporter and deployd on every host in the servers list.
          "tag:prod:9100"
          "tag:beta:9100"
          "tag:preview:9100"
          "tag:servers:9100"
          "tag:prod:9099"
          "tag:beta:9099"
          "tag:preview:9099"
          "tag:servers:9099"

          # fiberdb's plaintext metrics listener (FIBERDB_DEBUG_LISTEN_ADDR,
          # nix/modules/fiberdb.nix), which serves /metrics and nothing else.
          "tag:prod:56901"
          "tag:beta:56901"

          # The tsnet metrics listener on the fiberdb nodes. Not a scrape
          # target today; it is the destination the metrics grant below is
          # for, and an app-layer grant opens no packet filter of its own.
          "tag:fiberdb:9001"

          # Litestream metrics on main and headscale, headscale's own
          # metrics, and backupd's snapshot-age gauge on prod.
          "tag:prod:54909"
          "tag:servers:54909"
          "tag:servers:59090"
          "tag:prod:9098"

          # The restic rest-server's /metrics. monitor also pushes its own
          # backups there as a tag:servers member, below.
          "tag:tjoda:80"
        ];
      }

      {
        action = "accept";
        src = [
          "tag:servers"
          "tag:prod"
          "tag:beta"
          "tag:preview"
        ];
        dst = [ "tag:cache:80" ];
      }

      # CI tells deployd what built. Port 9099 is read-only, 9101 is not.
      {
        action = "accept";
        src = [ "tag:ci" ];
        dst = [
          "tag:prod:9101"
          "tag:beta:9101"
          "tag:preview:9101"
          "tag:servers:9101"
        ];
      }

      # deployd's read-only status page.
      {
        action = "accept";
        src = [ "group:admins" ];
        dst = [
          "tag:prod:9099"
          "tag:beta:9099"
          "tag:preview:9099"
          "tag:servers:9099"
        ];
      }

      # FiberDB's environment switcher reads deployd's preview list.
      {
        action = "accept";
        src = [
          "tag:fiberdb"
          "tag:pr-preview"
        ];
        dst = [ "tag:preview:9099" ];
      }

      # Off-site backups: restic push and litestream replication.
      {
        action = "accept";
        src = [
          "tag:servers"
          "tag:prod"
        ];
        dst = [ "tag:tjoda:80" ];
      }

      # Prod snapshots. Complete even where the operator rule already covers it.
      {
        action = "accept";
        src = [
          "tag:beta"
          "tag:preview"
          "group:admins"
        ];
        dst = [ "tag:backupd:80" ];
      }
    ];

    grants = [
      # Previews carry the same WhoIs middleware as fiberdb, so staff need
      # the cap on both or every write on a preview 403s.
      {
        src = [ "group:admins" ];
        dst = [
          "tag:fiberdb"
          "tag:pr-preview"
        ];
        app = {
          "sandefjordfiber.no/cap/fiberdb" = [ { admin = true; } ];
        };
      }
      # Separate rules so caps accumulate per peer: kd (admins + debuggers)
      # gets admin+debug; the monitor scraper gets metrics only.
      {
        src = [ "group:debuggers" ];
        dst = [
          "tag:fiberdb"
          "tag:pr-preview"
        ];
        app = {
          "sandefjordfiber.no/cap/fiberdb" = [ { debug = true; } ];
        };
      }
      {
        src = [ "tag:monitor" ];
        dst = [ "tag:fiberdb" ];
        app = {
          "sandefjordfiber.no/cap/fiberdb" = [ { metrics = true; } ];
        };
      }

      # backupd's second authz layer: the hosts that consume snapshots may
      # only fetch the newest one; enumerating and reading history is an
      # operator capability (list implies read.all).
      {
        src = [
          "tag:beta"
          "tag:preview"
        ];
        dst = [ "tag:backupd" ];
        app = {
          "sandefjordfiber.no/cap/backupd" = [
            {
              read = {
                latest = true;
                all = false;
              };
              list = false;
            }
          ];
        };
      }
      {
        src = [ "group:admins" ];
        dst = [ "tag:backupd" ];
        app = {
          "sandefjordfiber.no/cap/backupd" = [
            {
              read = {
                latest = true;
                all = true;
              };
              list = true;
            }
          ];
        };
      }
    ];

    ssh = [
      # NEVER REMOVE: the operator's SSH counterpart of the guard rule.
      {
        action = "accept";
        src = [ "kd@sandefjordfiber.no" ];
        dst = [
          "autogroup:tagged"
          "autogroup:self"
        ];
        users = [
          "kradalby"
          "root"
        ];
      }

      {
        action = "accept";
        src = [ "autogroup:member" ];
        dst = [ "autogroup:self" ];
        users = [
          "kradalby"
          "root"
        ];
      }

      {
        action = "accept";
        src = [ "group:admins" ];
        dst = [ "tag:lab" ];
        users = [
          "kradalby"
          "debian"
          "ubuntu"
          "root"
        ];
      }
    ];
  };
in
{
  age.secrets = {
    headscale-sfiber-oidc-secret = {
      file = ../../secrets/headscale-sfiber-oidc-secret.age;
      owner = "headscale";
    };
    # Gigahost key with read-write on the sfiber.headscale.no zone only.
    headscale-sfiber-gigahost-dns-api-key = {
      file = ../../secrets/headscale-sfiber-gigahost-dns-api-key.age;
      owner = "headscale";
    };
    # The live server's identity.
    headscale-sfiber-noise-private-key = {
      file = ../../secrets/headscale-sfiber-noise-private-key.age;
      owner = "headscale";
    };
  };

  services.headscales.sfiber = {
    id = 1;
    serverUrl = "https://headscale.sandefjordfiber.no";
    baseDomain = "sfiber.headscale.no";
    dnsApiKeyFile = config.age.secrets.headscale-sfiber-gigahost-dns-api-key.path;
    noiseKeyFile = config.age.secrets.headscale-sfiber-noise-private-key.path;
    secrets = [ config.age.secrets.headscale-sfiber-oidc-secret.path ];
    settings = {
      policy.path = pkgs.writeText "acl.hujson" (builtins.toJSON policy);
      oidc = {
        issuer = "https://accounts.google.com";
        client_id = "1026896937346-1jp915qlv0ch0r0hb3mb545pl7l9uav1.apps.googleusercontent.com";
        client_secret = "file:${config.age.secrets.headscale-sfiber-oidc-secret.path}";
        allowed_domains = [ "sandefjordfiber.no" ];
        require_provider_at_startup = false;
      };
    };
  };
}

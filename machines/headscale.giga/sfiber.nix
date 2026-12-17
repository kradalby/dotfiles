# Adopted from the sfiber repo's nix/headscale/headscale.nix ahead of the
# migration (README.md); delete that copy after cutover. Until then this
# instance shares the OIDC client and the sfiber.headscale.no zone with the
# live server: enrol no nodes here.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  oidcSecret = ../../secrets/headscale-sfiber-oidc-secret.age;
  dnsKey = ../../secrets/headscale-sfiber-gigahost-dns-api-key.age;
  hasOidc = builtins.pathExists oidcSecret;
  hasDnsKey = builtins.pathExists dnsKey;
  # The live server's identity, added at migration (README.md).
  noiseKey = ../../secrets/headscale-sfiber-noise-private-key.age;
  hasNoiseKey = builtins.pathExists noiseKey;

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

      # Give each eligible PR guest its own tsnet identity. Enrollment must
      # use an ephemeral key so retired guests do not accumulate nodes.
      # Closing the PR removes the guest; this tag-owner declaration does not
      # enforce enrollment attributes or immediate control-plane cleanup.
      "tag:pr-preview" = [ "group:admins" ];

      # backupd is its own identity rather than a port on main so both the
      # ACL rule and the capability grant can name exactly it.
      "tag:backupd" = [ "group:admins" ];

      # The tailsql read-only DB consoles on main/beta.
      "tag:fiberdbsql" = [ "group:admins" ];

      # kradalby-infra nodes join with forced-tag keys; declared here only
      # so rules may reference the tags. tag:cache = tsnixcache,
      # tag:tjoda = the restic/minio backup targets, tag:ci = the garnix
      # CI VM (build-success pokes to deployd).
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

    # Monitor flows name specific ports. Broader exceptions include the
    # operator guard, staff application tags and admin-network access.
    # FiberDB application rights are enforced separately through grants.
    acls = [
      # NEVER REMOVE: the operator always reaches everything, independent of
      # group membership and autogroup semantics — the lockout guard for
      # every future policy change.
      {
        action = "accept";
        src = [ "kd@sandefjordfiber.no" ];
        dst = [ "*:*" ];
      }

      # Staff reach the fiberdb surfaces, PR previews, and the tailsql DB
      # consoles; what they may DO on fiberdb is decided by the grants below.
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

      # Staff reach the Grafana dashboard through its tailscale-auth proxy
      # (proxy-to-grafana serves http on :80 and injects the caller identity).
      {
        action = "accept";
        src = [ "group:admins" ];
        dst = [ "tag:grafana:80" ];
      }

      # Staff can reach the internal admin network via subnet router
      {
        action = "accept";
        src = [ "group:admins" ];
        dst = [ "adminnett:*" ];
      }

      # The scraper/prober reaches the exporters it is configured to scrape
      # in nix/monitor/monitoring.nix — one port per job, never a whole node:
      # every port on every tagged node also meant fiberdb's tsnet :80, i.e.
      # the customer database, on a host with no human behind it.
      #
      # ICMP is not port-scoped in the tailnet filter — it is accepted when
      # any rule pairs the two nodes — so the infra-ping job keeps working
      # through these same rules. Prometheus reaches the local blackbox and
      # minside probes over loopback, which the tailnet never sees.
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

      # Cache access for closures missing from the local store. Deployment
      # must obtain required build outputs without host-side compilation.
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

      # CI sends build-output metadata: previews notify when the guest
      # builds; system deployment waits for the all-green action. Deployd
      # selects the current git target and must verify its closure before
      # activation. Systems have a revision readback; preview guests
      # currently lack that check. Cache signatures establish a separate
      # trust property. Port 9099 is read-only; tag:servers identifies the
      # intended infrastructure hosts, not an enumeration of live members.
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

      # Staff read deployd's webstatus page (and /metrics) on each host's
      # read-only metrics port. The operator already reaches it via the guard
      # rule above; this extends it to the rest of the admins.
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
      # This rule lets prod/beta and PR application identities reach the
      # preview host's read-only port. CI has a separate write-port rule;
      # broader operator and network rules mean port 9101 is not CI-exclusive.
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

      # Prod snapshots: beta's refresh, preview seeding, and operator
      # fetch-latest-backup. Listed in full even where the guard already
      # covers a member — the rule should read as the complete truth.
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

      # Ordinary members may SSH to their own devices; staff also have
      # the separate lab-device rule below.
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
  # Each piece stays off until kradalby adds its secret.
  age.secrets =
    lib.optionalAttrs hasOidc {
      headscale-sfiber-oidc-secret = {
        file = oidcSecret;
        owner = "headscale";
      };
    }
    // lib.optionalAttrs hasDnsKey {
      # Gigahost key with read-write on the sfiber.headscale.no zone only.
      headscale-sfiber-gigahost-dns-api-key = {
        file = dnsKey;
        owner = "headscale";
      };
    }
    // lib.optionalAttrs hasNoiseKey {
      headscale-sfiber-noise-private-key = {
        file = noiseKey;
        owner = "headscale";
      };
    };

  services.headscales.sfiber = {
    id = 1;
    serverUrl = "https://headscale.sandefjordfiber.no";
    baseDomain = "sfiber.headscale.no";
    dnsApiKeyFile =
      if hasDnsKey then config.age.secrets.headscale-sfiber-gigahost-dns-api-key.path else null;
    noiseKeyFile =
      if hasNoiseKey then config.age.secrets.headscale-sfiber-noise-private-key.path else null;
    secrets = lib.optional hasOidc config.age.secrets.headscale-sfiber-oidc-secret.path;
    settings = {
      policy.path = pkgs.writeText "acl.hujson" (builtins.toJSON policy);
      oidc = lib.mkIf hasOidc {
        issuer = "https://accounts.google.com";
        client_id = "1026896937346-1jp915qlv0ch0r0hb3mb545pl7l9uav1.apps.googleusercontent.com";
        client_secret = "file:${config.age.secrets.headscale-sfiber-oidc-secret.path}";
        scope = [
          "openid"
          "profile"
          "email"
        ];
        allowed_domains = [ "sandefjordfiber.no" ];
        require_provider_at_startup = false;
      };
      prefixes = {
        v6 = "fd7a:115c:a1e0::/48";
        v4 = "100.64.0.0/10";
        allocation = "random";
      };
      dns.nameservers.global = [
        "1.1.1.1"
        "1.0.0.1"
      ];
    };
  };
}

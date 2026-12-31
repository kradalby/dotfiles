with builtins;
let
  # Post-quantum recipients, one file per host or person (README.md).
  pq = name: head (filter isString (split "\n" (readFile (./pq + "/${name}.pub"))));
  isPq = key: substring 0 7 key == "age1pq1";
  # A host without a post-quantum key yet. Its file in pq/ replaces the SSH key.
  pending = name: ssh: if pathExists (./pq + "/${name}.pub") then pq name else ssh;

  # age refuses to mix the two kinds in one file, so the kind of the hosts
  # decides which of our own keys can open it.
  users = {
    kradalby = pq "kradalby";
  };
  pendingUsers = {
    kradalby = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBV4ZjlUvRDs70qHD/Ldi6OTkFpDEFgfbXbqSnaL2Qup";
    kratail = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJjAKM+WX/sNJwMcgOv87DXfeXD/fGG7RyCF8svQNbLL";
    kraairm2 = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIH9CaLKIYSLK4qvaWDcqFZOTdI+oPSN+dOA1u531sJG9";
  };
  to = keys: attrValues (if all isPq keys then users else pendingUsers) ++ keys;

  hosts = {
    # Leiden hosts
    home-ldn = pq "home-ldn";
    dev-ldn = pq "dev-ldn";
    storage-bassan = pending "storage-bassan" "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJTZ76SNK6QJ2ptArkXstRNOdY1PxNHHon9gh3k+fDo+";
    storage-ldn = pq "storage-ldn";
    rpi5-ldn = pending "rpi5-ldn" "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHCZ2YG1xvb9BJjYbv9MWWeqhjCNzZROWkwaPQFM76/T";
    ts1p-ldn = pending "ts1p-ldn" "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHXka6MsWIgSNxAyhdILZ7+hWbR4CvWgKdBCVQWQM/MV";

    core-oracldn = pq "core-oracldn";

    dev-oracfurt = pq "dev-oracfurt";

    # Tjoda hosts
    core-tjoda = pq "core-tjoda";

    # Bare-metal builder + tsnixcache + incus host
    gigabuilder = pq "gigabuilder";

    # garnix CI VM (Incus guest on gigabuilder)
    garnix = pq "garnix";

    # Gateway VM on core.giga (IncusOS), routes IPv4
    gw-giga = pq "gw-giga";

    # headscale VM on core.giga (IncusOS)
    headscale-giga = pq "headscale-giga";

    # ts1p VM on core.giga (IncusOS)
    ts1p-giga = pending "ts1p-giga" "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIISREDHmDWKWYwc7s2OERUF/lyjrFKOCt9WzTrPGog7l";

    # web and dev VMs on core.giga (IncusOS)
    web-giga = pq "web-giga";
    dev-giga = pq "dev-giga";

    # storage VM on core.giga (IncusOS)
    storage-giga = pq "storage-giga";
  };

  # Hosts still pending cannot read this one.
  global = to (filter isPq (attrValues hosts));
  hermes = [
    (pending "hermes" "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKfWEXEfU7GzLuVpwwROL3wjQCYIdPPa/08m6kSRWkHu")
  ];
  mail = [
    (pending "mail-giga" "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJws0f+bSv9y4GJo6TA2cnR3aqU3iLP5sAOIVZkBC6R/")
  ];
  mcp = [
    (pending "mcp-giga" "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBEoSBxohhwkJpRWi1BqYaNeJXKhKumVYExg/GhiSrD9")
  ];
in
with builtins;
{
  # Cloudflare zone-edit token: only the DNS-01 ACME hosts (common/acme.nix).
  "cloudflare-token.age".publicKeys = to [
    hosts.core-oracldn
    hosts.gigabuilder
  ];
  # DDNS token: only the hosts running common/ddns.nix.
  "cloudflare-ddns-token.age".publicKeys = to [
    hosts.storage-ldn
    hosts.core-tjoda
  ];

  # Restic
  "restic-home-ldn-token.age".publicKeys = to [ hosts.home-ldn ];
  "restic-core-oracldn-token.age".publicKeys = to [ hosts.core-oracldn ];
  "restic-dev-oracfurt-token.age".publicKeys = to [ hosts.dev-oracfurt ];
  "restic-dev-ldn-token.age".publicKeys = to [ hosts.dev-ldn ];
  "restic-dev-giga-token.age".publicKeys = to [ hosts.dev-giga ];
  "restic-core-tjoda-token.age".publicKeys = to [ hosts.core-tjoda ];
  "restic-storage-ldn-token.age".publicKeys = to [ hosts.storage-ldn ];
  "restic-kraairm2-token.age".publicKeys = to [ ];
  "restic-kratail-token.age".publicKeys = to [ ];
  "restic-storage-bassan-token.age".publicKeys = to [ hosts.storage-bassan ];
  "restic-gigabuilder-token.age".publicKeys = to [ hosts.gigabuilder ];
  "restic-web-giga-token.age".publicKeys = to [ hosts.web-giga ];
  # No host: opens the archive of the old Proton mail, tagged `final`, in proton.ldn.fap.no on
  # restic-ldn and restic-tjoda, and 0a34993f7d8bc0ca467f779ff7889903 on Jotta.
  "restic-proton-ldn-token.age".publicKeys = to [ ];

  # Syncthing: shared encryption passphrase for the untrusted offsite mirror
  # (storage.bassan). Held only by the trusted senders; bassan is NOT a recipient.
  "syncthing-storage-enc.age".publicKeys = to [
    hosts.storage-ldn
    hosts.core-tjoda
  ];

  # headscale
  "headscale-private-key.age".publicKeys = to [ hosts.core-oracldn ];
  "headscale-noise-private-key.age".publicKeys = to [ hosts.core-oracldn ];

  # Grafana
  "timemachine-htpasswd.age".publicKeys = to [ hosts.core-oracldn ];
  "grafana-admin.age".publicKeys = to [ hosts.core-oracldn ];
  "grafana-secret-key.age".publicKeys = to [ hosts.core-oracldn ];
  "grafana-mcp-env.age".publicKeys = to [ hosts.core-oracldn ];
  "mcphub-env.age".publicKeys = to mcp;
  "mcphub-freshrss.age".publicKeys = to mcp;
  "mcphub-tailscale.age".publicKeys = to mcp;
  "mcphub-unifi.age".publicKeys = to mcp;
  "mcphub-comet-studio-ldn.age".publicKeys = to mcp;
  "mcphub-comet-black.age".publicKeys = to mcp;
  "mcphub-nanokvm-core-ldn.age".publicKeys = to mcp;
  "mcphub-nanokvm-core-tjoda.age".publicKeys = to mcp;
  "umami-app-secret.age".publicKeys = to [ hosts.core-oracldn ];

  "alertmanager-env.age".publicKeys = to [ hosts.core-oracldn ];

  "oci-usage-exporter.age".publicKeys = to [ hosts.core-oracldn ];
  # GITHUB_STAR_FEED_URL: the private feed URL, token included
  "github-star-feed.age".publicKeys = to [ hosts.core-oracldn ];

  # ghdl: GHDL_GITHUB_TOKEN + TS_AUTHKEY
  "ghdl.age".publicKeys = to [ hosts.core-oracldn ];
  "energyd.age".publicKeys = to [ hosts.core-oracldn ];

  # Mail accounts of the round-trip probe (machines/mail.giga/README.md). Needs the
  # file: secrets-sync fails on a line without one.
  "mail-roundtrip.age".publicKeys = to [ hosts.core-oracldn ];

  # hermes is untrusted: its key stays out of `hosts` so `global` (fleet join
  # key and friends) never includes it.
  "hermes-env.age".publicKeys = to hermes;
  # Its own tagged single-use join key (infrastructure authkey_hermes.tf).
  "hermes-tskey.age".publicKeys = to hermes;
  # mcp.giga runs community code: like hermes, out of `hosts` and `global`.
  "mcp-giga-tskey.age".publicKeys = to mcp;
  # mail.giga faces the internet: like hermes, out of `hosts` and `global`.
  # Its own tagged single-use join key (infrastructure tailscale/).
  "mail-giga-tskey.age".publicKeys = to mail;
  "stalwart-admin.age".publicKeys = to mail;
  # Password of the Stalwart metrics (machines/mail.giga/README.md). Needs the
  # file: secrets-sync fails on a line without one.
  # "stalwart-metrics.age".publicKeys = to (mail ++ [ hosts.core-oracldn ]);
  # Enterprise licence key; must be issued for kradalby.no.
  "stalwart-license.age".publicKeys = to mail;
  # Models behind the Stalwart spam filter.
  "stalwart-anthropic-key.age".publicKeys = to mail;
  "restic-mail-giga-token.age".publicKeys = to mail;
  # x11vnc password; macOS Screen Sharing refuses no-auth VNC.
  "hermes-vnc.age".publicKeys = to hermes;
  # Webapp OIDC client registered in tsidp.
  "hermes-oidc.age".publicKeys = to hermes;
  # API_SERVER_KEY for apps; read it with agenix -d.
  "hermes-api.age".publicKeys = to hermes;
  # Its own restic repo password (machines/hermes/restic.nix).
  "restic-hermes-token.age".publicKeys = to hermes;

  # garage (RPC secret + admin token; token also in setec for the
  # infrastructure garage/ tofu root)
  "garage.age".publicKeys = to [ hosts.core-tjoda ];

  # litestream (per-host garage keys; also in setec under
  # garage/tjoda/litestream-<host>/ for the tofu grants)
  "litestream-oracldn.age".publicKeys = to [ hosts.core-oracldn ];
  "litestream-oracfurt.age".publicKeys = to [ hosts.dev-oracfurt ];
  "litestream-web-giga.age".publicKeys = to [ hosts.web-giga ];
  "litestream-giga.age".publicKeys = to [ hosts.headscale-giga ];
  # Its own restic repo password (machines/headscale.giga/restic.nix).
  "restic-headscale-giga-token.age".publicKeys = to [ hosts.headscale-giga ];

  # headscale.giga instances (machines/headscale.giga/*.nix). The Gigahost
  # keys are each scoped to that instance's zone only.
  "headscale-sfiber-oidc-secret.age".publicKeys = to [ hosts.headscale-giga ];
  "headscale-sfiber-gigahost-dns-api-key.age".publicKeys = to [ hosts.headscale-giga ];
  "headscale-kradalby-gigahost-dns-api-key.age".publicKeys = to [ hosts.headscale-giga ];
  "headscale-hsnet-gigahost-dns-api-key.age".publicKeys = to [ hosts.headscale-giga ];
  # The live servers' identities.
  "headscale-kradalby-noise-private-key.age".publicKeys = to [ hosts.headscale-giga ];
  "headscale-sfiber-noise-private-key.age".publicKeys = to [ hosts.headscale-giga ];

  # golink
  "golink-tskey.age".publicKeys = to [ hosts.core-oracldn ];

  # hugin
  "hugin-tskey.age".publicKeys = to [ hosts.core-tjoda ];
  # HUGIN_TOKEN_MAPBOX; hugin serves it to the frontend via /tokens, which
  # returns {} without it and leaves the photo maps blank.
  "hugin-env.age".publicKeys = to [ hosts.core-tjoda ];

  # hvor
  "hvor-tskey.age".publicKeys = to [ hosts.web-giga ];
  "hvor-env.age".publicKeys = to [ hosts.web-giga ];

  # mcp-gate's tsnet node (tag:mcp-gate, single-use, authkey_mcp_gate.tf).
  "mcp-gate-tskey.age".publicKeys = to mcp;

  # asparges's tsnet node (tag:asparges, single-use, authkey_asparges.tf).
  "asparges-tskey.age".publicKeys = to [ hosts.core-oracldn ];
  "asparges-caldav.age".publicKeys = to [ hosts.core-oracldn ];
  # The same for production (authkey_asparges_giga.tf).
  "asparges-giga-tskey.age".publicKeys = to [ hosts.web-giga ];
  "asparges-giga-caldav.age".publicKeys = to [ hosts.web-giga ];
  "leidenquiz-tskey.age".publicKeys = to [ hosts.web-giga ];

  # krapage
  "krapage-tskey.age".publicKeys = to [ hosts.web-giga ];
  # Shared by the three home.ldn homekit bridges (tag:homekit, reusable —
  # from infrastructure/tailscale authkey_homekit.tf). Root:0400; the bridges
  # read it via LoadCredential.
  "homekit-tskey.age".publicKeys = to [ hosts.home-ldn ];
  # tsnixcache's kradalby-tailnet node (authkey_tsnixcache.tf).
  "tsnixcache-tskey.age".publicKeys = to [ hosts.gigabuilder ];
  # tsnixcache's sfiber node (tag:cache, single-use). tsnet re-presents its key
  # on every start, and headscale reads a different tagged key as a retag that
  # must be valid, so this node needs its own key, never a shared one.
  "tsnixcache-sfiber-tskey.age".publicKeys = to [ hosts.gigabuilder ];
  # restic-tjoda's sfiber tsnet node (tag:tjoda, single-use); own key for the
  # same reason as tsnixcache-sfiber-tskey.
  "restic-sfiber-tskey.age".publicKeys = to [ hosts.core-tjoda ];
  # tsrestic's node restic-giga (tag:tsrestic, single-use).
  "tsrestic-giga-tskey.age".publicKeys = to [ hosts.storage-giga ];
  # tsrestic's node tsrestic-ldn (tag:tsrestic, single-use).
  "tsrestic-ldn-tskey.age".publicKeys = to [ hosts.storage-ldn ];
  # Jottacloud personal login token, works once.
  "tsrestic-giga-jotta.age".publicKeys = to [ hosts.storage-giga ];
  # tsjit (machines/ts1p.giga/README.md).
  "tsjit-tskey.age".publicKeys = to [ hosts.ts1p-giga ];
  "tsjit-tailscale.age".publicKeys = to [ hosts.ts1p-giga ];
  "tsjit-discord.age".publicKeys = to [ hosts.ts1p-giga ];
  "krapage-env.age".publicKeys = to [ hosts.web-giga ];

  # WIFI
  "ldn-wifi.age".publicKeys = to [ hosts.rpi5-ldn ];

  # nefit-homekit
  "nefit-homekit-env.age".publicKeys = to [ hosts.home-ldn ];
  "picnic-mcp-env.age".publicKeys = to mcp;
  # Stalwart keys for agents (machines/mcp.giga/mail-mcp.md). Need their
  # files: secrets-sync fails on a line without one.
  "mail-mcp.age".publicKeys = to mcp;
  # "mail-write-mcp.age".publicKeys = to mcp;

  # ts1p (setec) — OP_SERVICE_ACCOUNT_TOKEN (+ optional TS_AUTHKEY) EnvironmentFile
  "ts1p-op-token.age".publicKeys = to [ hosts.ts1p-ldn ];
  "ts1p-giga-env.age".publicKeys = to [ hosts.ts1p-giga ];

  # Fleet host-join key: single-use, minted on demand (authkey -reusable=false)
  # and spent the moment a host joins, so the committed copy is normally a
  # burned key. Root-only on-host (common/tskey.nix); every service carries its
  # own key (sole exception: the grafana proxy, see tskey.nix). Recipients stay
  # broad because
  # any host may need to rebuild-join, and a spent one-time key is inert.
  "tailscale-preauthkey.age".publicKeys = global;
  # headscale.kradalby.no join key, one single-use key per dev host.
  "headscale-kradalby-dev-ldn-preauthkey.age".publicKeys = to [ hosts.dev-ldn ];
  "headscale-kradalby-dev-giga-preauthkey.age".publicKeys = to [ hosts.dev-giga ];
  # sfiber tailnet join key, scoped to its consumers (gigabuilder tailscaled,
  # dev.ldn plural instance, core.tjoda s3 proxy; garnix has its own CI key).
  "headscale-sfiber-client-preauthkey.age".publicKeys = to [
    hosts.gigabuilder
    hosts.dev-ldn
    hosts.core-tjoda
  ];

  # dev.giga's own, so its joins never touch the key the hosts above share.
  "headscale-sfiber-dev-giga-preauthkey.age".publicKeys = to [ hosts.dev-giga ];

  # tsnixcache (gigabuilder serves the binary cache); both its tsnet nodes have
  # their own keys (tsnixcache-tskey, tsnixcache-sfiber-tskey above).
  "tsnixcache-sign-key.age".publicKeys = to [ hosts.gigabuilder ];

  # sfiber tailnet membership for the garnix VM (tag:ci, forced by the
  # key): build-success pokes to the sfiber deployd hosts.
  "headscale-sfiber-ci-preauthkey.age".publicKeys = to [ hosts.garnix ];

  # garnix CI (decrypted on the garnix VM)
  "garnix-database-password.age".publicKeys = to [ hosts.garnix ];
  "garnix-jwt-key.age".publicKeys = to [ hosts.garnix ];
  "garnixlogs.age".publicKeys = to [ hosts.garnix ];
  "garnix-opensearch-credential.age".publicKeys = to [ hosts.garnix ];
  "garnix-repo-secrets-key.age".publicKeys = to [ hosts.garnix ];
  "garnix-repo-secrets-key-pub.age".publicKeys = to [ hosts.garnix ];
  "garnix-action-runner-ssh.age".publicKeys = to [ hosts.garnix ];
  "garnix-remote-builder-ssh.age".publicKeys = to [ hosts.garnix ];
  "garnix-github-app-id.age".publicKeys = to [ hosts.garnix ];
  "garnix-github-app-pk.age".publicKeys = to [ hosts.garnix ];
  "garnix-github-client-id.age".publicKeys = to [ hosts.garnix ];
  "garnix-github-client-secret.age".publicKeys = to [ hosts.garnix ];
  "garnix-github-webhook-secret.age".publicKeys = to [ hosts.garnix ];
}

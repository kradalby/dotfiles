with builtins;
let
  users = {
    kradalby = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBV4ZjlUvRDs70qHD/Ldi6OTkFpDEFgfbXbqSnaL2Qup";
    kratail = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJjAKM+WX/sNJwMcgOv87DXfeXD/fGG7RyCF8svQNbLL";
    kraairm2 = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIH9CaLKIYSLK4qvaWDcqFZOTdI+oPSN+dOA1u531sJG9";
  };

  hosts = {
    # Leiden hosts
    core-ldn = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICRRxykpKi6wemG1DPI+9gpWtbGQWGP1D5xb6oATreAv";
    home-ldn = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHfmOgoC9GlB9r1lTBEnDp6YO8/FDgGRMEAv+A9sB7de";
    dev-ldn = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHNrRieVfrCvnqNbuxEr06c6D1/lhGlEIvS8NNQhrmJt";
    storage-bassan = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJTZ76SNK6QJ2ptArkXstRNOdY1PxNHHon9gh3k+fDo+";
    storage-ldn = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICj6c1im2tC/E1ZYlFtryyqNui58+onflUqBiVOuc1on";
    rpi5-ldn = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHCZ2YG1xvb9BJjYbv9MWWeqhjCNzZROWkwaPQFM76/T";
    ts1p-ldn = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHXka6MsWIgSNxAyhdILZ7+hWbR4CvWgKdBCVQWQM/MV";

    core-oracldn = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGEe9eIMf462ZQhE8Nl9jyUscRtTTYeAIPRN2kvO3cdC";

    dev-oracfurt = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIE65s/hRn34v5UNhSIC8/JN/452hLdqn131gVqqBTPnl";

    # Tjoda hosts
    core-tjoda = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBSqEhLLds8shw8HMOSpN8UMBFjLPTCyg1TjHKqXvm1W";

    # Bare-metal builder + tsnixcache + incus host
    gigabuilder = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIfxql6LaBrlxvBDywHRWULRocO9Yo57DlrlsdDCkcis";

    # garnix CI VM (Incus guest on gigabuilder)
    garnix = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIH4QDcKi9nGekv41QHPMC8Wv+FfQ6PCE1vrvA0an9SxW";

    # Gateway VM on core.giga (IncusOS), routes IPv4
    gw-giga = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICbFD6lsrzEwoaJvZqll6aOyF3hHtTvZgtK7EuyGvFJL";

    # headscale VM on core.giga (IncusOS)
    headscale-giga = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKDC05kw7l2JLTB5MqkJXcx8tEGm94OR92ahQx5KL27X";

    # ts1p VM on core.giga (IncusOS)
    ts1p-giga = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIISREDHmDWKWYwc7s2OERUF/lyjrFKOCt9WzTrPGog7l";

    # web and dev VMs on core.giga (IncusOS)
    web-giga = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAII3fAZmCbSt0orvpo2FW1+YCy0nXr44yHmw8eSUaLj1d";
    dev-giga = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEFzTwNLIRjl90BqijOOBYqNugfoDXFKJgnRtDVxOgeV";

    # storage VM on core.giga (IncusOS)
    storage-giga = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIB/sHnRQdEKJGjpn9tnh0XZQ6XhedxtvAhYtUAamMi/H";
  };

  global = (attrValues users) ++ (attrValues hosts);
  u = attrValues users;
  hermes = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKfWEXEfU7GzLuVpwwROL3wjQCYIdPPa/08m6kSRWkHu"
  ];
  mail = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJws0f+bSv9y4GJo6TA2cnR3aqU3iLP5sAOIVZkBC6R/"
  ];
  mcp = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBEoSBxohhwkJpRWi1BqYaNeJXKhKumVYExg/GhiSrD9"
  ];
  # Opens the fleet after an approval: out of `hosts` and `global`, so that its
  # key reads only what is named for it. Uncomment with the host key and the files:
  # secrets-sync fails on a line without one.
  # deploy = [
  #   "ssh-ed25519 <host key of deploy.giga>"
  # ];
in
with builtins;
{
  # deploy.giga (machines/deploy.giga/README.md).
  # "deploy-giga-tskey.age".publicKeys = u ++ deploy;
  # "headscale-sfiber-deploy-giga-preauthkey.age".publicKeys = u ++ deploy;
  # "restic-deploy-giga-token.age".publicKeys = u ++ deploy;

  # Cloudflare zone-edit token: only the DNS-01 ACME hosts (common/acme.nix).
  "cloudflare-token.age".publicKeys = u ++ [
    hosts.core-oracldn
    hosts.gigabuilder
  ];
  # DDNS token: only the hosts running common/ddns.nix.
  "cloudflare-ddns-token.age".publicKeys = u ++ [
    hosts.storage-ldn
    hosts.core-tjoda
  ];

  # Restic
  "restic-home-ldn-token.age".publicKeys = u ++ [ hosts.home-ldn ];
  "restic-core-oracldn-token.age".publicKeys = u ++ [ hosts.core-oracldn ];
  "restic-dev-oracfurt-token.age".publicKeys = u ++ [ hosts.dev-oracfurt ];
  "restic-dev-ldn-token.age".publicKeys = u ++ [ hosts.dev-ldn ];
  "restic-dev-giga-token.age".publicKeys = u ++ [ hosts.dev-giga ];
  "restic-core-tjoda-token.age".publicKeys = u ++ [ hosts.core-tjoda ];
  "restic-storage-ldn-token.age".publicKeys = u ++ [ hosts.storage-ldn ];
  "restic-kraairm2-token.age".publicKeys = u;
  "restic-kratail-token.age".publicKeys = u;
  "restic-storage-bassan-token.age".publicKeys = u ++ [ hosts.storage-bassan ];
  "restic-gigabuilder-token.age".publicKeys = u ++ [ hosts.gigabuilder ];
  "restic-web-giga-token.age".publicKeys = u ++ [ hosts.web-giga ];
  # No host: opens the archive of the old Proton mail, tagged `final`, in proton.ldn.fap.no on
  # restic-ldn and restic-tjoda, and 0a34993f7d8bc0ca467f779ff7889903 on Jotta.
  "restic-proton-ldn-token.age".publicKeys = u;

  # Syncthing: shared encryption passphrase for the untrusted offsite mirror
  # (storage.bassan). Held only by the trusted senders; bassan is NOT a recipient.
  "syncthing-storage-enc.age".publicKeys = u ++ [
    hosts.storage-ldn
    hosts.core-tjoda
  ];

  # headscale
  "headscale-private-key.age".publicKeys = u ++ [ hosts.core-oracldn ];
  "headscale-noise-private-key.age".publicKeys = u ++ [ hosts.core-oracldn ];

  # Grafana
  "timemachine-htpasswd.age".publicKeys = u ++ [ hosts.core-oracldn ];
  "grafana-admin.age".publicKeys = u ++ [ hosts.core-oracldn ];
  "grafana-secret-key.age".publicKeys = u ++ [ hosts.core-oracldn ];
  "grafana-mcp-env.age".publicKeys = u ++ [ hosts.core-oracldn ];
  "mcphub-env.age".publicKeys = u ++ mcp;
  "mcphub-freshrss.age".publicKeys = u ++ mcp;
  "mcphub-tailscale.age".publicKeys = u ++ mcp;
  "mcphub-unifi.age".publicKeys = u ++ mcp;
  "mcphub-comet-studio-ldn.age".publicKeys = u ++ mcp;
  "mcphub-comet-black.age".publicKeys = u ++ mcp;
  "mcphub-nanokvm-core-ldn.age".publicKeys = u ++ mcp;
  "mcphub-nanokvm-core-tjoda.age".publicKeys = u ++ mcp;
  "umami-app-secret.age".publicKeys = u ++ [ hosts.core-oracldn ];

  "alertmanager-env.age".publicKeys = u ++ [ hosts.core-oracldn ];

  "oci-usage-exporter.age".publicKeys = u ++ [ hosts.core-oracldn ];
  # GITHUB_STAR_FEED_URL: the private feed URL, token included
  "github-star-feed.age".publicKeys = u ++ [ hosts.core-oracldn ];

  # ghdl: GHDL_GITHUB_TOKEN + TS_AUTHKEY
  "ghdl.age".publicKeys = u ++ [ hosts.core-oracldn ];
  "energyd.age".publicKeys = u ++ [ hosts.core-oracldn ];

  # Mail accounts of the round-trip probe (machines/mail.giga/README.md). Needs the
  # file: secrets-sync fails on a line without one.
  "mail-roundtrip.age".publicKeys = u ++ [ hosts.core-oracldn ];

  # hermes is untrusted: its key stays out of `hosts` so `global` (fleet join
  # key and friends) never includes it.
  "hermes-env.age".publicKeys = u ++ hermes;
  # Its own tagged single-use join key (infrastructure authkey_hermes.tf).
  "hermes-tskey.age".publicKeys = u ++ hermes;
  # mcp.giga runs community code: like hermes, out of `hosts` and `global`.
  "mcp-giga-tskey.age".publicKeys = u ++ mcp;
  # mail.giga faces the internet: like hermes, out of `hosts` and `global`.
  # Its own tagged single-use join key (infrastructure tailscale/).
  "mail-giga-tskey.age".publicKeys = u ++ mail;
  "stalwart-admin.age".publicKeys = u ++ mail;
  # Password of the Stalwart metrics (machines/mail.giga/README.md). Needs the
  # file: secrets-sync fails on a line without one.
  # "stalwart-metrics.age".publicKeys = u ++ mail ++ [ hosts.core-oracldn ];
  # Enterprise licence key; must be issued for kradalby.no.
  "stalwart-license.age".publicKeys = u ++ mail;
  # Models behind the Stalwart spam filter.
  "stalwart-anthropic-key.age".publicKeys = u ++ mail;
  "restic-mail-giga-token.age".publicKeys = u ++ mail;
  # x11vnc password; macOS Screen Sharing refuses no-auth VNC.
  "hermes-vnc.age".publicKeys = u ++ hermes;
  # Webapp OIDC client registered in tsidp.
  "hermes-oidc.age".publicKeys = u ++ hermes;
  # API_SERVER_KEY for apps; read it with ragenix -d.
  "hermes-api.age".publicKeys = u ++ hermes;
  # Its own restic repo password (machines/hermes/restic.nix).
  "restic-hermes-token.age".publicKeys = u ++ hermes;

  # garage (RPC secret + admin token; token also in setec for the
  # infrastructure garage/ tofu root)
  "garage.age".publicKeys = u ++ [ hosts.core-tjoda ];

  # litestream (per-host garage keys; also in setec under
  # garage/tjoda/litestream-<host>/ for the tofu grants)
  "litestream-oracldn.age".publicKeys = u ++ [ hosts.core-oracldn ];
  "litestream-oracfurt.age".publicKeys = u ++ [ hosts.dev-oracfurt ];
  "litestream-web-giga.age".publicKeys = u ++ [ hosts.web-giga ];
  "litestream-giga.age".publicKeys = u ++ [ hosts.headscale-giga ];
  # Its own restic repo password (machines/headscale.giga/restic.nix).
  "restic-headscale-giga-token.age".publicKeys = u ++ [ hosts.headscale-giga ];

  # headscale.giga instances (machines/headscale.giga/*.nix). The Gigahost
  # keys are each scoped to that instance's zone only.
  "headscale-sfiber-oidc-secret.age".publicKeys = u ++ [ hosts.headscale-giga ];
  "headscale-sfiber-gigahost-dns-api-key.age".publicKeys = u ++ [ hosts.headscale-giga ];
  "headscale-kradalby-gigahost-dns-api-key.age".publicKeys = u ++ [ hosts.headscale-giga ];
  "headscale-hsnet-gigahost-dns-api-key.age".publicKeys = u ++ [ hosts.headscale-giga ];
  # The live servers' identities.
  "headscale-kradalby-noise-private-key.age".publicKeys = u ++ [ hosts.headscale-giga ];
  "headscale-sfiber-noise-private-key.age".publicKeys = u ++ [ hosts.headscale-giga ];

  # golink
  "golink-tskey.age".publicKeys = u ++ [ hosts.core-oracldn ];

  # hugin
  "hugin-tskey.age".publicKeys = u ++ [ hosts.core-tjoda ];
  # HUGIN_TOKEN_MAPBOX; hugin serves it to the frontend via /tokens, which
  # returns {} without it and leaves the photo maps blank.
  "hugin-env.age".publicKeys = u ++ [ hosts.core-tjoda ];

  # hvor
  "hvor-tskey.age".publicKeys = u ++ [ hosts.web-giga ];
  "hvor-env.age".publicKeys = u ++ [ hosts.web-giga ];

  # mcp-gate's tsnet node (tag:mcp-gate, single-use, authkey_mcp_gate.tf).
  "mcp-gate-tskey.age".publicKeys = u ++ mcp;

  # asparges's tsnet node (tag:asparges, single-use, authkey_asparges.tf).
  "asparges-tskey.age".publicKeys = u ++ [ hosts.core-oracldn ];
  "asparges-caldav.age".publicKeys = u ++ [ hosts.core-oracldn ];
  # The same for production (authkey_asparges_giga.tf).
  "asparges-giga-tskey.age".publicKeys = u ++ [ hosts.web-giga ];
  "asparges-giga-caldav.age".publicKeys = u ++ [ hosts.web-giga ];
  "leidenquiz-tskey.age".publicKeys = u ++ [ hosts.web-giga ];

  # krapage
  "krapage-tskey.age".publicKeys = u ++ [ hosts.web-giga ];
  # Shared by the three home.ldn homekit bridges (tag:homekit, reusable —
  # from infrastructure/tailscale authkey_homekit.tf). Root:0400; the bridges
  # read it via LoadCredential.
  "homekit-tskey.age".publicKeys = u ++ [ hosts.home-ldn ];
  # tsnixcache's kradalby-tailnet node (authkey_tsnixcache.tf).
  "tsnixcache-tskey.age".publicKeys = u ++ [ hosts.gigabuilder ];
  # tsnixcache's sfiber node (tag:cache, single-use). tsnet re-presents its key
  # on every start, and headscale reads a different tagged key as a retag that
  # must be valid, so this node needs its own key, never a shared one.
  "tsnixcache-sfiber-tskey.age".publicKeys = u ++ [ hosts.gigabuilder ];
  # restic-tjoda's sfiber tsnet node (tag:tjoda, single-use); own key for the
  # same reason as tsnixcache-sfiber-tskey.
  "restic-sfiber-tskey.age".publicKeys = u ++ [ hosts.core-tjoda ];
  # tsrestic's node restic-giga (tag:tsrestic, single-use).
  "tsrestic-giga-tskey.age".publicKeys = u ++ [ hosts.storage-giga ];
  # tsrestic's node tsrestic-ldn (tag:tsrestic, single-use).
  "tsrestic-ldn-tskey.age".publicKeys = u ++ [ hosts.storage-ldn ];
  # Jottacloud personal login token, works once.
  "tsrestic-giga-jotta.age".publicKeys = u ++ [ hosts.storage-giga ];
  # tsjit (machines/ts1p.giga/README.md).
  "tsjit-tskey.age".publicKeys = u ++ [ hosts.ts1p-giga ];
  "tsjit-tailscale.age".publicKeys = u ++ [ hosts.ts1p-giga ];
  "tsjit-discord.age".publicKeys = u ++ [ hosts.ts1p-giga ];
  "krapage-env.age".publicKeys = u ++ [ hosts.web-giga ];

  # WIFI
  "ldn-wifi.age".publicKeys = u ++ [
    hosts.dev-ldn
    hosts.rpi5-ldn
  ];

  # nefit-homekit
  "nefit-homekit-env.age".publicKeys = u ++ [ hosts.home-ldn ];
  "picnic-mcp-env.age".publicKeys = u ++ mcp;
  # Stalwart keys for agents (machines/mcp.giga/mail-mcp.md). Need their
  # files: secrets-sync fails on a line without one.
  "mail-mcp.age".publicKeys = u ++ mcp;
  # "mail-write-mcp.age".publicKeys = u ++ mcp;

  # ts1p (setec) — OP_SERVICE_ACCOUNT_TOKEN (+ optional TS_AUTHKEY) EnvironmentFile
  "ts1p-op-token.age".publicKeys = u ++ [ hosts.ts1p-ldn ];
  "ts1p-giga-env.age".publicKeys = u ++ [ hosts.ts1p-giga ];

  # Fleet host-join key: single-use, minted on demand (authkey -reusable=false)
  # and spent the moment a host joins, so the committed copy is normally a
  # burned key. Root-only on-host (common/tskey.nix); every service carries its
  # own key (sole exception: the grafana proxy, see tskey.nix). Recipients stay
  # broad because
  # any host may need to rebuild-join, and a spent one-time key is inert.
  "tailscale-preauthkey.age".publicKeys = global;
  # headscale.kradalby.no join key, one single-use key per dev host.
  "headscale-kradalby-dev-ldn-preauthkey.age".publicKeys = u ++ [ hosts.dev-ldn ];
  "headscale-kradalby-dev-giga-preauthkey.age".publicKeys = u ++ [ hosts.dev-giga ];
  # sfiber tailnet join key, scoped to its consumers (gigabuilder tailscaled,
  # dev.ldn plural instance, core.tjoda s3 proxy; garnix has its own CI key).
  "headscale-sfiber-client-preauthkey.age".publicKeys = u ++ [
    hosts.gigabuilder
    hosts.dev-ldn
    hosts.core-tjoda
  ];

  # dev.giga's own, so its joins never touch the key the hosts above share.
  "headscale-sfiber-dev-giga-preauthkey.age".publicKeys = u ++ [ hosts.dev-giga ];

  # tsnixcache (gigabuilder serves the binary cache); both its tsnet nodes have
  # their own keys (tsnixcache-tskey, tsnixcache-sfiber-tskey above).
  "tsnixcache-sign-key.age".publicKeys = u ++ [ hosts.gigabuilder ];

  # sfiber tailnet membership for the garnix VM (tag:ci, forced by the
  # key): build-success pokes to the sfiber deployd hosts.
  "headscale-sfiber-ci-preauthkey.age".publicKeys = u ++ [ hosts.garnix ];

  # garnix CI (decrypted on the garnix VM)
  "garnix-database-password.age".publicKeys = u ++ [ hosts.garnix ];
  "garnix-jwt-key.age".publicKeys = u ++ [ hosts.garnix ];
  "garnixlogs.age".publicKeys = u ++ [ hosts.garnix ];
  "garnix-opensearch-credential.age".publicKeys = u ++ [ hosts.garnix ];
  "garnix-repo-secrets-key.age".publicKeys = u ++ [ hosts.garnix ];
  "garnix-repo-secrets-key-pub.age".publicKeys = u ++ [ hosts.garnix ];
  "garnix-action-runner-ssh.age".publicKeys = u ++ [ hosts.garnix ];
  "garnix-remote-builder-ssh.age".publicKeys = u ++ [ hosts.garnix ];
  "garnix-github-app-id.age".publicKeys = u ++ [ hosts.garnix ];
  "garnix-github-app-pk.age".publicKeys = u ++ [ hosts.garnix ];
  "garnix-github-client-id.age".publicKeys = u ++ [ hosts.garnix ];
  "garnix-github-client-secret.age".publicKeys = u ++ [ hosts.garnix ];
  "garnix-github-webhook-secret.age".publicKeys = u ++ [ hosts.garnix ];
}

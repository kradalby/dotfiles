{
  config,
  pkgs,
  lib,
  ...
}:
let
  meta = import ../../metadata/mcp.nix;
  proxyAddr = "127.0.0.1:63481";

  # Ours: admin-owned, so the SSRF guard lets them reach loopback and the
  # tailnet and ''${VAR} in their headers expands from the hub's secrets.
  own = url: {
    inherit url;
    owner = "admin";
    # Turns a dead idle upstream disconnected, which the alert sees.
    enableKeepAlive = true;
  };
  # Remote: owned by no user, so the hub expands none of its environment for
  # them (persisted OAuth tokens included) and keeps redirect checks on.
  remote = url: {
    inherit url;
    owner = "upstream";
  };
  local = port: own "http://127.0.0.1:${toString port}/mcp";

  # Physical KVMs, keyed by the group name suffix. Each gets a hub-only group
  # (kvm-<name>), absent from metadata groups, so no client loads one by
  # default: a session opts in with `mcp-hub kvm-<name>` (home/mcp.nix).
  # Tailnet names; the hub reaches them via the tag:mcphub -> tag:kvm grant.
  comets = {
    studio-ldn = {
      host = "studio-ldn-kvm";
      port = 63482;
    };
    black = {
      host = "black-kvm";
      port = 63483;
    };
  };
  # NanoKVMs serve MCP themselves; the Bearer key is from Settings > MCP and
  # lives in its own mcphub-nanokvm-<name> env file, so a missing one fails CI.
  nanokvms = {
    core-ldn = "core-ldn-kvm";
    core-tjoda = "core-tjoda-kvm";
  };
  nanokvmKey = name: "NANOKVM_${lib.toUpper (lib.replaceStrings [ "-" ] [ "_" ] name)}_KEY";
  nanokvmSecrets = map (name: "mcphub-nanokvm-${name}") (lib.attrNames nanokvms);
  kvms = lib.attrNames comets ++ lib.attrNames nanokvms;

  servers = {
    grafana = own "http://grafana-mcp.dalby.ts.net/mcp";
    # TODO: community MCP — check periodically for an official alternative
    picnic = local 63470 // {
      # It answers the newer protocol's probe with HTTP 500, not 4xx, so the
      # hub never falls back on its own.
      protocolNegotiation = "legacy";
    };
    nixos = local 63473;
    cook = own "https://cook-mcp.dalby.ts.net/mcp";
    # OAuth (dynamic client registration), authorised once by the admin in the dashboard.
    rex = remote "https://www.superlogical.com/rex/community-mcp";
    context7 = remote "https://mcp.context7.com/mcp";
    exa = remote "https://mcp.exa.ai/mcp";
    umami = own "http://umami-mcp.dalby.ts.net/mcp" // {
      headers.Authorization = "Bearer \${UMAMI_API_KEY}";
    };
    # github-mcp-server's http mode takes the token per request.
    github = own "http://127.0.0.1:63475/" // {
      headers.Authorization = "Bearer \${GITHUB_RO_TOKEN}";
    };
    github-write = own "http://127.0.0.1:63476/" // {
      headers.Authorization = "Bearer \${GITHUB_RW_TOKEN}";
    };
    # TODO: community MCP — check periodically for an official alternative
    freshrss = local 63478;
    # TODO: community MCP — check periodically for an official alternative
    tailscale = local 63479;
    # TODO: community MCP — check periodically for an official alternative
    unifi = local 63480;
    # TODO: Gradient (`gradient mcp`, read-only without --control) when it replaces garnix.
  }
  # The owner's mail (mail-mcp.nix). Its units exist only with their secrets.
  // lib.optionalAttrs (config.age.secrets ? mail-mcp) { mail = local 63488; }
  // lib.optionalAttrs (config.age.secrets ? mail-write-mcp) { mail-write = local 63487; }
  // lib.mapAttrs' (name: c: lib.nameValuePair "kvm-${name}" (local c.port)) comets
  // lib.mapAttrs' (
    name: host:
    lib.nameValuePair "kvm-${name}" (
      own "http://${host}.dalby.ts.net/api/mcp"
      // {
        headers.Authorization = "Bearer \${${nanokvmKey name}}";
      }
    )
  ) nanokvms;

  # Only some tools of a server. A tool limit leaves its prompts and resources
  # open, so those are closed too.
  only = name: tools: {
    inherit name tools;
    prompts = [ ];
    resources = [ ];
  };

  # Metadata groups are what clients load. The others are hub-only, so a
  # client opts in per session. The tailnet policy names the groups a caller may
  # use on mcp-gate, which is the only way in.
  groups = lib.zipAttrsWith (_: lib.concatLists) [
    meta.groups
    {
      dev = [ "github" ];
      infra = [
        "umami"
        "tailscale"
        "unifi"
      ];
      personal = [
        "freshrss"
        (only "picnic" [
          "picnic_browse_recipes"
          "picnic_build_shopping_list"
          "picnic_find_meal_combinations"
          "picnic_get_cart"
          "picnic_get_deliveries"
          "picnic_get_delivery"
          "picnic_get_delivery_position"
          "picnic_get_delivery_scenario"
          "picnic_get_delivery_slots"
          "picnic_get_image"
          "picnic_get_multiple_recipe_ingredients"
          "picnic_get_order_status"
          "picnic_get_own_recipes"
          "picnic_get_product_details"
          "picnic_get_promotions"
          "picnic_get_recipe"
          "picnic_get_recipe_ingredients"
          "picnic_get_saved_recipes"
          "picnic_get_suggestions"
          "picnic_search"
        ])
        (only "cook" [
          "aggregate_nutrition"
          "auth_status"
          "branded_lookup"
          "check_category"
          "convert_units"
          "get_nutrition"
          "import_recipe"
          "list_recipes"
          "lookup_ingredient"
          "pantry_depleted"
          "pantry_expiring"
          "pantry_list"
          "pantry_recipes"
          "read_recipe"
          "reference_intakes"
          "render_report"
          "search_recipes"
          "shopping_list"
          "validate"
        ])
      ];
      github-write = [ "github-write" ];
      # Changes the order or the account, or shows payment and personal data.
      picnic-write = [
        (only "picnic" [
          "picnic_add_recipe_to_cart"
          "picnic_add_to_cart"
          "picnic_cancel_delivery"
          "picnic_clear_cart"
          "picnic_generate_2fa_code"
          "picnic_get_payment_profile"
          "picnic_get_user_details"
          "picnic_get_user_info"
          "picnic_get_wallet_transaction_details"
          "picnic_get_wallet_transactions"
          "picnic_rate_delivery"
          "picnic_remove_from_cart"
          "picnic_remove_recipe_from_cart"
          "picnic_save_recipe"
          "picnic_send_delivery_invoice_email"
          "picnic_set_delivery_slot"
          "picnic_unsave_recipe"
          "picnic_verify_2fa_code"
        ])
      ];
      cook-write = [
        (only "cook" [
          "login"
          "pantry_update"
          "write_config"
          "write_menu"
          "write_recipe"
        ])
      ];
    }
    (lib.genAttrs (lib.filter (name: servers ? ${name}) [
      "mail"
      "mail-write"
    ]) (name: [ name ]))
    (lib.genAttrs' kvms (name: lib.nameValuePair "kvm-${name}" [ "kvm-${name}" ]))
  ];

  # Stdio children would inherit the hub's secrets, so every local upstream is
  # its own loopback HTTP unit holding only its own secret.
  unit = exec: env: secret: {
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    environment = env;
    restartTriggers = lib.optional (secret != null) config.age.secrets.${secret}.file;
    serviceConfig = {
      ExecStart = exec;
      DynamicUser = true;
      Restart = "always";
      RestartSec = "15s";
    }
    // lib.optionalAttrs (secret != null) { EnvironmentFile = config.age.secrets.${secret}.path; };
  };
  proxied =
    port: pkg:
    lib.escapeShellArgs [
      (lib.getExe pkgs.mcp-proxy)
      "--port=${toString port}"
      "--pass-environment"
      "--"
      (lib.getExe pkg)
    ];
  # One comet-kvm per device, so a group can only ever reach its own KVM.
  # The password stays in a root-owned credential; comet-kvm reads it on login.
  comet =
    name: c:
    lib.recursiveUpdate
      (unit (proxied c.port pkgs.comet-kvm) {
        COMET_KVM_CONFIG = pkgs.writeText "comet-${name}.json" (
          builtins.toJSON {
            comets.${name} = {
              url = "https://${c.host}.dalby.ts.net";
              password_command = [
                "${pkgs.coreutils}/bin/cat"
                "/run/credentials/mcp-comet-${name}.service/password"
              ];
            };
          }
        );
        # Its one-agent-at-a-time input lock.
        XDG_STATE_HOME = "/var/lib/mcp-comet-${name}";
      } null)
      {
        restartTriggers = [ config.age.secrets."mcphub-comet-${name}".file ];
        serviceConfig = {
          StateDirectory = "mcp-comet-${name}";
          LoadCredential = "password:${config.age.secrets."mcphub-comet-${name}".path}";
        };
      };
  github =
    port: extra:
    lib.escapeShellArgs (
      [
        (lib.getExe pkgs.github-mcp-server)
        "http"
        "--listen-host=127.0.0.1"
        "--port=${toString port}"
        "--toolsets=repos,issues,pull_requests,actions,context"
      ]
      ++ extra
    );
in
{
  # mcphub-env: JWT_SECRET, ADMIN_PASSWORD (first boot only) and the header
  # tokens above; mcphub-nanokvm-<name> holds only NANOKVM_<NAME>_KEY=;
  # mcphub-comet-<name> holds only that Comet's admin password; the others are
  # each upstream's own environment.
  age.secrets =
    lib.genAttrs
      (
        [
          "mcphub-env"
          "mcphub-freshrss"
          "mcphub-tailscale"
          "mcphub-unifi"
        ]
        ++ map (name: "mcphub-comet-${name}") (lib.attrNames comets)
        ++ nanokvmSecrets
      )
      (name: {
        file = ../../secrets/${name}.age;
      });

  # Modules pick these ports apart from each other; a clash shows only once both run.
  assertions = [
    {
      assertion = lib.allUnique (
        [
          config.services.mcphub.listenAddr
          proxyAddr
          config.services.mcp-gate.localAddr
        ]
        ++ lib.concatMap (s: lib.filter (lib.hasPrefix "127.0.0.1:") (lib.splitString "/" s.url)) (
          lib.attrValues servers
        )
      );
      message = "mcp.giga: two services share a loopback port";
    }
  ];

  my.postgres.databases = [ "mcphub" ];

  services.mcphub = {
    enable = true;
    listenAddr = "127.0.0.1:63472";
    inherit proxyAddr;
    baseUrl = meta.url;
    environmentFiles = map (name: config.age.secrets.${name}.path) ([ "mcphub-env" ] ++ nanokvmSecrets);
    settings = {
      mcpServers = lib.mapAttrs (_: s: { type = "streamable-http"; } // s) servers;
      groups = lib.mapAttrsToList (name: servers: { inherit name servers; }) groups;
    };
  };

  systemd.services = {
    mcphub.restartTriggers = map (name: config.age.secrets.${name}.file) (
      [ "mcphub-env" ] ++ nanokvmSecrets
    );
    mcp-nixos = unit (lib.getExe pkgs.mcp-nixos) {
      MCP_NIXOS_TRANSPORT = "http";
      MCP_NIXOS_HOST = "127.0.0.1";
      MCP_NIXOS_PORT = "63473";
      MCP_NIXOS_PATH = "/mcp";
    } null;
    mcp-github = unit (github 63475 [ "--read-only" ]) { } null;
    mcp-github-write = unit (github 63476 [ ]) { } null;
    mcp-freshrss = unit (proxied 63478 pkgs.freshrss-mcp) {
      FRESHRSS_URL = "http://rss-api.dalby.ts.net";
      FRESHRSS_READ_ONLY = "true";
    } "mcphub-freshrss";
    # --no-local: local diagnostics would describe this host, not the caller.
    mcp-tailscale =
      unit "${lib.getExe pkgs.tailscale-mcp} --http 127.0.0.1:63479 --no-local" { }
        "mcphub-tailscale";
    mcp-unifi = lib.recursiveUpdate (unit (proxied 63480 pkgs.unifi-mcp) {
      UNIFI_CACHE_DIR = "/var/cache/mcp-unifi";
    } "mcphub-unifi") { serviceConfig.CacheDirectory = "mcp-unifi"; };
  }
  // lib.mapAttrs' (name: c: lib.nameValuePair "mcp-comet-${name}" (comet name c)) comets;
}

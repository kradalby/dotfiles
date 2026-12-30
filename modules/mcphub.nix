{
  config,
  pkgs,
  lib,
  ...
}:
let
  cfg = config.services.mcphub;
  json = pkgs.formats.json { };
  listen = import ../lib/listen-addr.nix { inherit lib; } cfg.listenAddr;
  hub = "http://${cfg.listenAddr}";
  groups = lib.concatMapStringsSep "|" (g: lib.escapeRegex g.name) cfg.settings.groups;
in
{
  options.services.mcphub = {
    enable = lib.mkEnableOption "MCPHub MCP gateway";

    package = lib.mkPackageOption pkgs "mcphub" { };

    listenAddr = lib.mkOption {
      type = lib.types.str;
      example = "127.0.0.1:3000";
      description = "Address of the hub itself, as host:port. Keep it on loopback; only the proxy should reach it.";
    };

    proxyAddr = lib.mkOption {
      type = lib.types.str;
      example = "127.0.0.1:3001";
      description = "Address of the filtering nginx front, as host:port; expose this one.";
    };

    baseUrl = lib.mkOption {
      type = lib.types.str;
      description = "Public origin; upstream OAuth redirects to <baseUrl>/oauth/callback.";
    };

    settings = lib.mkOption {
      inherit (json) type;
      # Servers and groups are re-synced (pruned) every start, so dashboard
      # edits to them revert; systemConfig only seeds an empty database.
      description = "mcp_settings.json.";
    };

    environmentFiles = lib.mkOption {
      type = lib.types.listOf lib.types.path;
      default = [ ];
      description = "JWT_SECRET, ADMIN_PASSWORD and any \${VAR} in admin-owned servers.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.mcphub = {
      description = "MCPHub MCP gateway";
      wantedBy = [ "multi-user.target" ];
      requires = [ "postgresql.target" ];
      after = [
        "postgresql.target"
        "network-online.target"
      ];
      wants = [ "network-online.target" ];
      environment = {
        PORT = toString listen.port;
        MCPHUB_HOST = listen.host;
        MCPHUB_SETTING_PATH = json.generate "mcp_settings.json" cfg.settings;
        MCPHUB_SETTINGS_SYNC = "prune";
        USE_DB = "true";
        DB_URL = "postgresql://mcphub@localhost/mcphub?host=/run/postgresql";
        INSTALL_BASE_URL = cfg.baseUrl;
        # The nginx front on loopback sets X-Forwarded-For; trust only it.
        TRUST_PROXY = "loopback";
        # Per client address and minute. After a deploy all agents on a dev box
        # reconnect to every group at once.
        MCP_RATE_LIMIT_MAX = "6000";
        ENABLE_METRICS = "true";
        NODE_ENV = "production";
      };
      serviceConfig = {
        # Unset, upstream logs a generated admin password and signs logins
        # with a key that dies on restart.
        ExecStartPre = "${pkgs.runtimeShell} -c 'test -n \"$$JWT_SECRET\" -a -n \"$$ADMIN_PASSWORD\"'";
        ExecStart = lib.getExe cfg.package;
        DynamicUser = true;
        # Fixed name: postgres peer auth maps it to the mcphub role.
        User = "mcphub";
        StateDirectory = "mcphub";
        # Uploads and other runtime files land in the working directory.
        WorkingDirectory = "/var/lib/mcphub";
        EnvironmentFile = cfg.environmentFiles;
        Restart = "always";
        RestartSec = "15s";
        KillMode = "mixed";
        TimeoutStopSec = "30s";
      };
    };

    # Seeds an empty database only. The tailnet ACL is the MCP auth; the
    # dashboard and /api stay behind login, and the proxy hides the rest.
    services.mcphub.settings.systemConfig = {
      routing = {
        enableBearerAuth = false;
        enableGlobalRoute = false;
        skipAuth = false;
      };
      auth.allowRegistration = false;
      # Clients never log in to the hub; it is no OAuth authorization server.
      oauthServer.enabled = false;
      # Tool arguments and results (2FA codes, baskets) stay out of postgres and its backups.
      activityLog.storeToolPayload = false;
    };

    # The hub serves single servers, $smart, /openapi and per-user routes to
    # anyone who can reach it, groups or not. Only declared groups, the
    # login-protected dashboard and the upstream OAuth return go through.
    services.nginx = {
      enable = true;
      # Each open MCP session holds a stream: two connections per client and group.
      eventsConfig = "worker_connections 4096;";
      virtualHosts.mcphub = {
        listen = [ { addr = cfg.proxyAddr; } ];
        extraConfig = "access_log /var/log/nginx/mcphub.access.log;";
        locations = {
          "~ ^/mcp/(${groups})$" = {
            proxyPass = hub;
            extraConfig = ''
              # Browsers send Origin on cross-site requests; MCP clients do not.
              if ($http_origin) { return 403; }
              proxy_http_version 1.1;
              proxy_buffering off;
              proxy_read_timeout 1h;
            '';
          };
          # Everything under /api needs a dashboard login, except these
          # prefixes, which the hub exempts unconditionally; through
          # /api/<name>/tools/... they would run any tool.
          "/api/".proxyPass = hub;
          "~* ^/api/(better-auth|auth/better)".return = "404";
          "= /api/logs/stream" = {
            proxyPass = hub;
            extraConfig = ''
              # The EventSource carries the login token in the query string.
              access_log off;
              proxy_buffering off;
              proxy_read_timeout 1h;
            '';
          };
          "= /oauth/callback" = {
            proxyPass = hub;
            # Code and state ride in the query string.
            extraConfig = "access_log off;";
          };
          "= /health".proxyPass = hub;
          "= /readyz".proxyPass = hub;
          "= /config".proxyPass = hub;
          "= /public-config".proxyPass = hub;
          # Dashboard pages (routes from upstream's frontend App.tsx) and assets.
          "~ ^/(|index\\.html|favicon\\.ico|assets/[^/]+|login|servers|groups|prompts|resources|settings|users|logs|activity|skills|passkeys|credentials|oauth-applications|(market|cloud)(/[^/]+)?)$" =
            {
              proxyPass = hub;
              extraConfig = "limit_except GET { deny all; }";
            };
          # /openapi, /sse, /messages, /<user>/mcp, single servers, $smart and
          # the hub's own OAuth server.
          "/".return = "404";
        };
      };
    };
  };
}

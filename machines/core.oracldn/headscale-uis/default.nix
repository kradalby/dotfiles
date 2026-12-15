{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  packages = import ./packages.nix {
    pkgs = pkgs.unstable;
    inherit inputs;
  };
  headscale = config.services.headscale;
  upstream = "http://${headscale.settings.listen_addr}";
  runtime = "/run/headscale-uis";
  credentials = "/var/lib/headscale-ui-credentials";
  key = "${credentials}/headscale-api-key";
  keyUnit = "headscale-ui-key.service";
  loadKey = "headscale-api-key:${key}";
  inherit (import ./health.nix) healthPort;
  gatewayUser = "headscale-ui-gateway";
  definitions = import ./consoles.nix;
  backends = lib.filterAttrs (_: definition: definition ? port) definitions;
  backendUnits = lib.mapAttrsToList (name: _: "${name}.service") backends;
  backendPorts = lib.concatMapStringsSep ", " (backend: toString backend.port) (
    builtins.attrValues backends
  );
  addr = name: "127.0.0.1:${toString backends.${name}.port}";
  headscalePort = lib.last (lib.splitString ":" headscale.settings.listen_addr);
  backendUsers = lib.concatMapStringsSep ", " (name: ''"${name}"'') (builtins.attrNames backends);
  consoles = lib.mapAttrs (
    name: definition:
    definition
    // {
      host = "${name}.dalby.ts.net";
    }
    // lib.optionalAttrs (!(definition ? port)) { root = "${packages.${name}}/share"; }
  ) definitions;
  gatewayConf = import ./gateway.nix {
    inherit
      pkgs
      consoles
      runtime
      upstream
      healthPort
      ;
  };
  backendFirewall = pkgs.writeText "headscale-ui-backends.nft" ''
    destroy table inet headscale_ui_backends
    table inet headscale_ui_backends {
      chain input {
        type filter hook input priority -10; policy accept;
        iifname != "lo" tcp dport { ${backendPorts} } drop
      }
      chain output {
        type filter hook output priority -10; policy accept;
        oifname "lo" tcp dport { ${backendPorts} } meta skuid != "${gatewayUser}" reject with tcp reset
        # A console needs Headscale only; keep it away from the host's other loopback services.
        oifname "lo" meta skuid { ${backendUsers} } ct state new tcp dport != ${headscalePort} reject with tcp reset
        # Only the owning console may answer on its port, also while that console is down.
        ${lib.concatStringsSep "\n    " (
          lib.mapAttrsToList (
            name: backend: ''oifname "lo" tcp sport ${toString backend.port} meta skuid != "${name}" drop''
          ) backends
        )}
      }
    }
  '';
  headplaneConfig = pkgs.writeText "headplane.yaml" (
    builtins.toJSON {
      server = {
        host = "127.0.0.1";
        port = backends.headplane.port;
        base_path = "/admin";
        base_url = "https://${consoles.headplane.host}";
        cookie_secret_path = "/var/lib/headplane/cookie-secret";
        cookie_secure = true;
        data_path = "/var/lib/headplane";
        proxy_auth = {
          enabled = true;
          user_header = "Remote-User";
          email_header = "Remote-Email";
          name_header = "Remote-Name";
          picture_header = "Remote-Picture";
          allowed_cidrs = [ "127.0.0.1/32" ];
        };
      };
      headscale = {
        url = upstream;
        public_url = headscale.settings.server_url;
        api_key_path = "\${CREDENTIALS_DIRECTORY}/headscale-api-key";
      };
    }
  );
  provision = pkgs.writeShellApplication {
    name = "provision-headscale-console";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.jq
      pkgs.openssl
      pkgs.util-linux
    ];
    text = builtins.readFile ./provision.sh;
  };
  provisionConnection = name: {
    ExecStartPost = "!${lib.getExe provision} ${name} ${gatewayUser} ${consoles.${name}.host} ${addr name} ${upstream} ${credentials}";
    ReadWritePaths = [ credentials ];
  };
  withJWTSecret =
    name:
    pkgs.writeShellScript "${name}-start" ''
      set -eu
      umask 077
      secret="$STATE_DIRECTORY/encryption-key"
      if [ ! -s "$secret" ]; then
        ${lib.getExe pkgs.openssl} rand -hex 32 > "$secret.new"
        mv "$secret.new" "$secret"
      fi
      read -r JWT_SECRET < "$secret"
      export JWT_SECRET
      exec ${lib.getExe packages.${name}}
    '';
  sandbox = {
    NoNewPrivileges = true;
    ProtectSystem = "strict";
    ProtectHome = true;
    PrivateTmp = true;
    PrivateDevices = true;
    ProtectKernelTunables = true;
    ProtectControlGroups = true;
    RestrictSUIDSGID = true;
    LimitCORE = 0;
    RestrictAddressFamilies = [
      "AF_UNIX"
      "AF_INET"
      "AF_INET6"
    ];
    IPAddressDeny = "any";
    IPAddressAllow = "localhost";
  };
  backendUnit = name: {
    description = "${name} Headscale test console";
    wantedBy = [ "multi-user.target" ];
    requires = [
      "headscale-ui-backends.service"
      keyUnit
    ];
    after = [
      "headscale-ui-backends.service"
      keyUnit
    ];
    environment = {
      GOMAXPROCS = "2";
      UV_THREADPOOL_SIZE = "2";
    };
    serviceConfig = sandbox // {
      User = name;
      Group = name;
      # Disposable: a console with lost state provisions itself again on start.
      StateDirectory = name;
      StateDirectoryMode = "0700";
      UMask = "0077";
      # Test consoles must not push Headscale or Prometheus into swap.
      MemoryHigh = "384M";
      MemoryMax = "512M";
      # Yoofi exits 0 when it cannot bind.
      Restart = "always";
      RestartSec = 5;
      ExecStart = lib.getExe packages.${name};
    };
  };
in
{
  services.tailscale.services = lib.mapAttrs (name: _: {
    endpoints."tcp:443" = "tls-terminated-tcp://unix:${runtime}/ingress/${name}.sock";
  }) consoles;

  users.groups = lib.genAttrs ([ gatewayUser ] ++ builtins.attrNames backends) (_: { });
  users.users = lib.genAttrs (builtins.attrNames backends ++ [ gatewayUser ]) (name: {
    isSystemUser = true;
    group = name;
  });
  systemd.services = lib.mapAttrs (name: _: backendUnit name) backends // {
    # Tailnet grants must also cover apps that trust every connection to their backend.
    headscale-ui-backends = {
      description = "Private Headscale console listeners";
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${lib.getExe pkgs.nftables} -f ${backendFirewall}";
        ExecReload = "${lib.getExe pkgs.nftables} -f ${backendFirewall}";
        ExecStop = "${lib.getExe pkgs.nftables} delete table inet headscale_ui_backends";
      };
    };
    headscale-ui-key = {
      description = "Headscale console API key";
      wants = [ "headscale.service" ];
      after = [ "headscale.service" ];
      path = [
        pkgs.coreutils
        pkgs.findutils
        pkgs.jq
      ];
      serviceConfig = sandbox // {
        Type = "oneshot";
        RemainAfterExit = true;
        StateDirectory = "headscale-ui-credentials";
        StateDirectoryMode = "0700";
        UMask = "0077";
      };
      script = ''
        # Renew well before expiry; this unit runs again on boot and on Headscale updates.
        if [ -z "$(find "${key}" -size +0 -mtime -300 2>/dev/null)" ]; then
          tmp=$(mktemp "$STATE_DIRECTORY/.headscale-api-key.XXXXXX")
          trap 'rm -f "$tmp"' EXIT
          set -o pipefail
          ${lib.getExe headscale.package} --config ${headscale.configFile} api keys create --expiry 365d --output json |
            jq -erj '.key | select(type == "string" and length > 0)' > "$tmp"
          mv "$tmp" "${key}"
        fi
      '';
    };
    headplane = lib.recursiveUpdate (backendUnit "headplane") {
      environment.HEADPLANE_CONFIG_PATH = headplaneConfig;
      serviceConfig.LoadCredential = loadKey;
      preStart = ''
        secret="$STATE_DIRECTORY/cookie-secret"
        if [ ! -s "$secret" ]; then
          printf '%s' "$(${lib.getExe pkgs.openssl} rand -hex 16)" > "$secret.new"
          mv "$secret.new" "$secret"
        fi
      '';
    };
    headscale-panel = lib.recursiveUpdate (backendUnit "headscale-panel") {
      environment = {
        SYSTEM_PORT = addr "headscale-panel";
        SYSTEM_BASE_URL = "https://${consoles.headscale-panel.host}";
        FRONTEND_DIR = "${packages.headscale-panel-frontend}/share";
      };
      serviceConfig = provisionConnection "headscale-panel" // {
        WorkingDirectory = "/var/lib/headscale-panel";
        ExecStart = withJWTSecret "headscale-panel";
      };
    };
    headscale-yoofi = lib.recursiveUpdate (backendUnit "headscale-yoofi") {
      environment = {
        SERVER_LISTEN = addr "headscale-yoofi";
        HEADSCALE_SERVER = upstream;
        DIST_FRONTEND = "${packages.headscale-yoofi-frontend}/share";
        SQLITE_LOCATION = "/var/lib/headscale-yoofi/database.db";
        RE_GENERATE_R = "/var/lib/headscale-yoofi/encryption-key";
        PRODUCTION_BUILD = "true";
      };
      serviceConfig = provisionConnection "headscale-yoofi" // {
        ExecStart = withJWTSecret "headscale-yoofi";
      };
    };
    panescale = lib.recursiveUpdate (backendUnit "panescale") {
      environment = {
        HOST = "127.0.0.1";
        PORT = toString backends.panescale.port;
        ORIGIN = "https://${consoles.panescale.host}";
        HEADSCALE_URL = upstream;
        TAILSCALE_LOCALAPI_SOCKET = "/run/panescale/disabled-tailscaled.sock";
      };
      serviceConfig = {
        LoadCredential = loadKey;
        ExecStart = pkgs.writeShellScript "panescale-start" ''
          set -eu
          HEADSCALE_API_KEY=$(cat "$CREDENTIALS_DIRECTORY/headscale-api-key")
          export HEADSCALE_API_KEY
          exec ${lib.getExe packages.panescale}
        '';
        InaccessiblePaths = [ "-/run/tailscale" ];
      };
    };
    headscale-ui-gateway = {
      description = "Headscale test console ingress";
      wantedBy = [ "multi-user.target" ];
      requires = [ "headscale-ui-backends.service" ];
      after = [ "headscale-ui-backends.service" ] ++ backendUnits;
      wants = backendUnits;
      serviceConfig = sandbox // {
        User = gatewayUser;
        Group = gatewayUser;
        RuntimeDirectory = "headscale-uis";
        RuntimeDirectoryMode = "0700";
        UMask = "0077";
        ExecStartPre = "${pkgs.coreutils}/bin/install -d -m 0700 ${runtime}/ingress";
        ExecStart = "${lib.getExe pkgs.nginx} -e stderr -c ${gatewayConf}";
        KillSignal = "SIGQUIT";
        Restart = "always";
        RestartSec = 5;
      };
    };
  };
}

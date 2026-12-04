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
  runtime = "/run/headscale-uis";
  keyDir = "/run/headscale-ui-key";
  inherit (import ./health.nix) healthPort;
  gatewayUser = "headscale-ui-gateway";
  apiGroup = "headscale-ui-api";
  definitions = import ./consoles.nix;
  backends = lib.filterAttrs (_: definition: !(definition.static or false)) definitions;
  consoles = lib.mapAttrs (
    name: definition:
    definition
    // {
      host = "${name}.dalby.ts.net";
    }
    // (
      if definition.static or false then
        { root = "${packages.${name}}/share"; }
      else
        { socket = "/run/${name}/http.sock"; }
    )
  ) definitions;
  gatewayConf = import ./gateway.nix {
    inherit
      keyDir
      pkgs
      consoles
      runtime
      healthPort
      ;
    upstream = headscale.settings.listen_addr;
  };
  key = pkgs.writeShellApplication {
    name = "headscale-ui-key";
    runtimeInputs = [
      headscale.package
      pkgs.jq
    ];
    text = builtins.readFile ./key.sh;
  };
  headplaneConfig = pkgs.writeText "headplane.yaml" (
    builtins.toJSON {
      server = {
        host = "127.0.0.1";
        port = 3000;
        base_path = "/admin";
        base_url = "https://${consoles.headplane.host}";
        cookie_secret_path = "/run/headplane/cookie-secret";
        cookie_secure = true;
        proxy_auth = {
          enabled = true;
          user_header = "Remote-User";
        };
        data_path = "/var/lib/headplane";
      };
      headscale = {
        url = "http://localhost";
        public_url = headscale.settings.server_url;
        api_key = "tailnet-managed";
      };
    }
  );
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
  };
  backendUnit = name: {
    description = "${name} Headscale test console";
    wantedBy = [ "multi-user.target" ];
    wants = [ "headscale-ui-gateway.service" ];
    after = [ "headscale-ui-gateway.service" ];
    environment = {
      HEADSCALE_UI_API_SOCKET = "${runtime}/api.sock";
      HEADSCALE_UI_SOCKET = consoles.${name}.socket;
      GOMAXPROCS = "2";
      UV_THREADPOOL_SIZE = "2";
    };
    serviceConfig = sandbox // {
      User = name;
      Group = name;
      SupplementaryGroups = [ apiGroup ];
      RuntimeDirectory = name;
      RuntimeDirectoryMode = "0750";
      UMask = "0007";
      PrivateNetwork = true;
      RestrictAddressFamilies = [ "AF_UNIX" ];
      Restart = "on-failure";
      RestartSec = 5;
      ExecStart = lib.getExe packages.${name};
    };
  };
in
{
  services.tailscale.services = lib.mapAttrs (name: _: {
    endpoints."tcp:443" = "tls-terminated-tcp://unix:${runtime}/ingress/${name}.sock";
  }) consoles;

  users.groups = lib.genAttrs (
    [
      apiGroup
      gatewayUser
    ]
    ++ builtins.attrNames backends
  ) (_: { });
  # The privileged key helper must only open files in a root-owned directory.
  systemd.tmpfiles.rules = [ "d ${keyDir} 0750 root ${gatewayUser} -" ];
  users.users =
    lib.mapAttrs (name: _: {
      isSystemUser = true;
      group = name;
    }) backends
    // {
      ${gatewayUser} = {
        isSystemUser = true;
        group = apiGroup;
      };
    };

  systemd.services = lib.mapAttrs (name: _: backendUnit name) backends // {
    headplane = lib.recursiveUpdate (backendUnit "headplane") {
      environment.HEADPLANE_CONFIG_PATH = headplaneConfig;
      preStart = ''
        umask 077
        ${lib.getExe pkgs.openssl} rand -hex 16 | tr -d '\n' > "$RUNTIME_DIRECTORY/cookie-secret"
      '';
      serviceConfig = {
        StateDirectory = "headplane";
        StateDirectoryMode = "0700";
      };
    };
    headcontrol = lib.recursiveUpdate (backendUnit "headcontrol") {
      serviceConfig.WorkingDirectory = "${packages.headcontrol}/share/headcontrol";
      serviceConfig.ExecStart = "${lib.getExe packages.headcontrol} -db /run/headcontrol/settings.db";
    };
    headscale-panel = lib.recursiveUpdate (backendUnit "headscale-panel") {
      environment = {
        SYSTEM_BASE_URL = "https://${consoles.headscale-panel.host}";
        FRONTEND_DIR = "${packages.headscale-panel-frontend}/share";
        JWT_SECRET_FILE = "/var/lib/headscale-panel/encryption-key";
      };
      preStart = ''
        umask 077
        if [ ! -s "$JWT_SECRET_FILE" ]; then
          ${lib.getExe pkgs.openssl} rand -hex 32 > "$JWT_SECRET_FILE.new"
          mv "$JWT_SECRET_FILE.new" "$JWT_SECRET_FILE"
        fi
      '';
      serviceConfig = {
        StateDirectory = "headscale-panel";
        StateDirectoryMode = "0700";
        WorkingDirectory = "/var/lib/headscale-panel";
      };
    };
    panescale = lib.recursiveUpdate (backendUnit "panescale") {
      environment = {
        SOCKET_PATH = consoles.panescale.socket;
        ORIGIN = "https://${consoles.panescale.host}";
        TAILSCALE_LOCALAPI_SOCKET = "/run/panescale/disabled-tailscaled.sock";
      };
      serviceConfig.InaccessiblePaths = [ "-/run/tailscale" ];
    };
    headscale-ui-gateway = {
      description = "Headscale test console ingress and API gateway";
      wantedBy = [ "multi-user.target" ];
      requires = [ "headscale.service" ];
      after = [ "headscale.service" ];
      partOf = [ "headscale.service" ];
      environment.HEADSCALE_UNIX_SOCKET = headscale.settings.unix_socket;
      path = [ pkgs.coreutils ];
      serviceConfig = sandbox // {
        User = gatewayUser;
        Group = apiGroup;
        SupplementaryGroups = [ gatewayUser ] ++ builtins.attrNames backends;
        RuntimeDirectory = "headscale-uis";
        RuntimeDirectoryMode = "0750";
        UMask = "0007";
        ExecStartPre = [
          "${pkgs.coreutils}/bin/install -d -m 0700 ${runtime}/ingress"
          "+${lib.getExe key} ${keyDir} create"
          "+${pkgs.coreutils}/bin/chgrp ${gatewayUser} ${keyDir}/authorization.conf"
          "+${pkgs.coreutils}/bin/chmod 0440 ${keyDir}/authorization.conf"
        ];
        ExecStart = "${lib.getExe pkgs.nginx} -e stderr -c ${gatewayConf}";
        ExecStopPost = "+${lib.getExe key} ${keyDir} revoke";
        KillSignal = "SIGQUIT";
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_INET"
        ];
        IPAddressDeny = "any";
        IPAddressAllow = "localhost";
        Restart = "always";
        RestartSec = 5;
        RuntimeMaxSec = "24h";
      };
    };
  };
}

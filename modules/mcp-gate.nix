{
  config,
  pkgs,
  lib,
  ...
}:
let
  cfg = config.services.mcp-gate;
in
{
  options.services.mcp-gate = {
    enable = lib.mkEnableOption "mcp-gate, which limits MCPHub access per group with tailnet grants";

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.mcp-gate;
      description = "mcp-gate package to use";
    };

    hubUrl = lib.mkOption {
      type = lib.types.str;
      example = "http://127.0.0.1:63481";
      description = "Where MCPHub's filtering proxy listens.";
    };

    localAddr = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1:63484";
      description = "Loopback address for /metrics and /healthz. The gate itself is on the tailnet only.";
    };

    authKeyFile = lib.mkOption {
      type = lib.types.path;
      description = "Tailnet key for the first start. The state directory holds the device afterwards.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.mcp-gate = {
      description = "Per-group access to MCPHub from tailnet grants";
      wantedBy = [ "multi-user.target" ];
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      environment = {
        MCP_GATE_HUB_URL = cfg.hubUrl;
        MCP_GATE_LOCAL_ADDR = cfg.localAddr;
        MCP_GATE_STATE_DIR = "/var/lib/mcp-gate";
        MCP_GATE_AUTH_KEY_FILE = "%d/tskey";
      };
      serviceConfig = {
        ExecStart = lib.getExe cfg.package;
        LoadCredential = "tskey:${cfg.authKeyFile}";
        DynamicUser = true;
        StateDirectory = "mcp-gate";
        StateDirectoryMode = "0700";
        Restart = "always";
        RestartSec = "15s";

        CapabilityBoundingSet = "";
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateTmp = true;
        ProtectControlGroups = true;
        ProtectHome = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectSystem = "strict";
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_INET"
          "AF_INET6"
          # tsnet watches the network interfaces.
          "AF_NETLINK"
        ];
        RestrictNamespaces = true;
        SystemCallFilter = [ "@system-service" ];
        SystemCallErrorNumber = "EPERM";
      };
    };
  };
}

# The owner's mail for agents, behind MCPHub (mcphub.nix): ./mail-mcp.md.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # The public name is on the certificate and in Stalwart's session URLs.
  stalwart = "mail.kradalby.no";
  # mcp-proxy outlives its server and still answers /status, so take it down too.
  jmap = pkgs.writeShellScript "jmap-mcp-or-exit" ''
    ${lib.getExe pkgs.jmap-mcp} "$@"
    kill -KILL $PPID
  '';
  secret = name: ../../secrets/${name}.age;
  # A server without its key is left out, here and in the hub.
  servers = lib.filterAttrs (name: _: config.age.secrets ? ${name}) all;
  all = {
    mail-mcp = {
      port = 63484;
      args = [ "--read-only" ];
    };
    mail-write-mcp = {
      port = 63487;
      args = [ "--enable-send" ];
    };
  };
in
{
  # svc:stalwart, so that Stalwart sees the tailnet address the keys are limited to.
  networking.hosts."100.109.91.206" = [ stalwart ];

  # Each holds only JMAP_MCP_TOKEN=, a Stalwart API key.
  age.secrets = lib.mapAttrs (name: _: { file = secret name; }) (
    lib.filterAttrs (name: _: builtins.pathExists (secret name)) all
  );

  systemd.services = lib.mapAttrs (name: s: {
    description = "Stalwart mail MCP server (${name})";
    wantedBy = [ "multi-user.target" ];
    after = [
      "network-online.target"
      "tailscaled.service"
    ];
    wants = [ "network-online.target" ];
    restartTriggers = [ config.age.secrets.${name}.file ];
    serviceConfig = {
      ExecStart = lib.escapeShellArgs (
        [
          (lib.getExe pkgs.mcp-proxy)
          # Whoever reaches the port has the mailbox; only the hub may.
          "--host=127.0.0.1"
          "--port=${toString s.port}"
          "--pass-environment"
          "--"
          jmap
          "stdio"
          "--session-url=https://${stalwart}/jmap/session"
          "--data-dir=/var/lib/${name}"
        ]
        ++ s.args
      );
      DynamicUser = true;
      StateDirectory = name;
      EnvironmentFile = config.age.secrets.${name}.path;
      Restart = "always";
      # It exits on a rejected key; a fast retry loop risks a ban by Stalwart.
      RestartSec = "5min";
    };
  }) servers;
}

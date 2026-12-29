# Per-group access to MCPHub from tailnet grants. Who gets what: mcp-gate.md.
{ config, ... }:
{
  # Works once, for the first login.
  age.secrets.mcp-gate-tskey.file = ../../secrets/mcp-gate-tskey.age;

  services.mcp-gate = {
    enable = true;
    hubUrl = "http://${config.services.mcphub.proxyAddr}";
    authKeyFile = config.age.secrets.mcp-gate-tskey.path;
  };
}

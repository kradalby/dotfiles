# MCPHub on core.oracldn (machines/core.oracldn/mcphub.nix) serves each group at
# <url>/mcp/<group>, through mcp-gate (mcp-gate.md there), where the tailnet
# policy names the groups each caller may use. The hub builds its groups from this list and personal
# clients (home/mcp.nix) register one entry per default group, so a server added
# to a group here reaches every personal client without client edits.
{
  url = "https://mcp-gate.dalby.ts.net";

  groups = {
    dev = [
      "nixos"
      "context7"
      "rex"
    ];
    research = [
      "exa"
      "context7"
    ];
    infra = [ "grafana" ];
    # Reads. The two groups below hold what changes something, so that the
    # policy can ask for an approval first. Their tools are listed in mcphub.nix.
    personal = [ ];
    picnic-write = [ ];
    cook-write = [ ];
  };
}

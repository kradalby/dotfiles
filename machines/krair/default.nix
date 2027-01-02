# Personal Mac configuration
{ pkgs, ... }: {
  imports = [
    ../../common/darwin/kradalby-base.nix
    ./rustic.nix
    ./claude-code.nix
    ./tsfido.nix
  ];

  homebrew = {
    casks = [
      "proton-mail-bridge"
    ];
  };

  home-manager.users.kradalby = {
    imports = [
      ../../home/atuin.nix
    ];
    my.atuin.enable = true; # personal account (shared with dev.ldn)

    my.packages.ai.codex = true;
    my.mcp.hub = true;
    # Reads the mailbox: machines/mcp.giga/mail-mcp.md. Changes are opt-in
    # per session: `claude --mcp-config "$(mcp-hub mail-write)"`.
    my.mcp.extraServers.hub-mail.url = "${(import ../../metadata/mcp.nix).url}/mcp/mail";
    # Agents here ask before they change something through the hub. Direct, not
    # through the hub: tsjit must see the device that asks.
    my.mcp.extraServers.tsjit.url = "https://tsjit.dalby.ts.net:8443/mcp";
    my.cooklang.recipes = "/Users/kradalby/cooklang";

    # Keep AutoUpdate independent of Office's online features.
    targets.darwin.defaults."com.microsoft.office" = {
      DiagnosticDataTypePreference = "ZeroDiagnosticData";
      ConnectedOfficeExperiencesPreference = false;
      OfficeExperiencesAnalyzingContentPreference = false;
      OfficeExperiencesDownloadingContentPreference = false;
      OptionalConnectedExperiencesPreference = false;
    };

    home.packages = with pkgs; [
      pm-cli
    ];
  };
}

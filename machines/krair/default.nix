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

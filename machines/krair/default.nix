# Personal Mac configuration
{ pkgs, ... }: {
  imports = [
    ../../common/darwin/kradalby-base.nix
    ./rustic.nix
    ./claude-code.nix
  ];

  environment.systemPackages = [ pkgs.lulu ];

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

    xdg.configFile."lulu/office.json".text = builtins.toJSON (import ./office-rules.nix);

    home.packages = with pkgs; [
      pm-cli
    ];
  };
}

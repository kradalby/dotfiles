# Personal Mac configuration
{ config, pkgs, ... }:
{
  imports = [
    ../../common/darwin/kradalby-base.nix
    ./rustic.nix
    ./claude-code.nix
  ];

  # This client can reach both the personal inference VIP and Pushgateway.
  launchd.user.agents.splash-health = {
    command = pkgs.lib.getExe (import ../../modules/splash/health.nix { inherit pkgs; });
    serviceConfig = {
      RunAtLoad = true;
      StartInterval = 300;
      StandardErrorPath = "${
        toString config.users.users.${config.system.primaryUser}.home
      }/Library/Logs/splash-health.log";
    };
  };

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

    home.packages = with pkgs; [
      pm-cli
    ];
  };
}

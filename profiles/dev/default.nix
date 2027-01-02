# Dev machine profile: a box where kradalby and a herd of coding agents work.
# Site-free on purpose; the host file brings the platform module, the network,
# its routes, and buildOnTarget in flake.nix (agents build locally).
{ pkgs, ... }:
let
  sshKeys = import ../../metadata/ssh.nix;
in
{
  imports = [
    ../../common/base.nix
    ../server.nix

    # Interactive userland (editor, shell tools) comes via home-manager
    # (pkgs/home-packages.nix); tmux + its config come via common/base.nix.
    ../../common/containers.nix

    ../../common/tailscale.nix
    ../../common/tsnixcache-client.nix

    ./ac-web.nix
    ./atuin.nix
    ./claude.nix
    ./codex-remote-control.nix
    ./gh-tokens.nix
    ./git.nix
    ./repos.nix
    ./resources.nix
    ./restic.nix
    ./rex.nix
    ./syncthing.nix
    ./tailnets.nix
    ./tmp.nix
  ];

  users.users.root.openssh.authorizedKeys.keys = sshKeys.main ++ sshKeys.kradalby;
  # The work Mac logs in as kradalby, never as root.
  users.users.kradalby.openssh.authorizedKeys.keys = sshKeys.work;
  users.users.kradalby.linger = true;

  security.sudo.extraRules = [
    {
      users = [ "kradalby" ];
      commands = [
        {
          command = "ALL";
          options = [ "NOPASSWD" ]; # "SETENV"
        }
      ];
    }
  ];

  environment.systemPackages = [
    # docker CLI to talk to podman.
    (pkgs.docker_29.override { clientOnly = true; })
    pkgs.lima-full
    pkgs.nodejs_26
    pkgs.incus
  ];

  home-manager.users.kradalby = {
    imports = [ ../../home/ac.nix ];
    my.packages.ai.codex = true;
    # Each dev host manages its own agent tabs.
    my.ac.permagents = [
      {
        repo = "dotfiles";
        role = "sessions";
      }
    ];
    my.mcp.hub = true;
    my.agents.extraInstructions = builtins.readFile ./agents.md;
    # They open the account's mail, calendar and files with no approval.
    my.ai.claude.disableClaudeAiConnectors = true;
  };
}

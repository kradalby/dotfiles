# Deploys the fleet and applies tofu, each after an approval; see ./README.md.
# Takes single modules of profiles/dev, never the profile: that is tag:dev, its
# shared GitHub token and signing key, and a Rex other boxes may enter.
{ lib, pkgs, ... }:
let
  sshKeys = import ../../metadata/ssh.nix;
in
{
  imports = [
    ../../common/base.nix
    ../../common/incus-vm-giga.nix
    ../../common/tailscale.nix
    ../../profiles/server.nix
    ../../profiles/dev/codex-remote-control.nix
    ../../profiles/dev/git.nix
    ../../profiles/dev/resources.nix
    ../../profiles/dev/restic.nix
    # The host list only. profiles/dev/rex.nix lets other boxes in.
    ../../profiles/dev/rex-hosts.nix
    ../../profiles/dev/syncthing.nix
    ../../profiles/dev/tmp.nix
  ];

  networking.hostName = "deploy";

  # ARC cap for this guest's RAM (common/incus-zfs.nix).
  boot.kernelParams = [ "zfs.zfs_arc_max=2147483648" ];
  services.earlyoom.enable = true;

  age.secrets = {
    tailscale-preauthkey.file = lib.mkForce ../../secrets/deploy-giga-tskey.age;
  };
  # Never tag:server or tag:dev: other boxes may enter those.
  services.tailscale.tags = [
    "tag:backup-client"
    "tag:bk-deploy-giga"
    "tag:deploy"
  ];

  # The profile also serves the Syncthing GUI on the tailnet. It has no login and
  # can add a folder anywhere, so here it stays on loopback.
  services.tailscale.services = lib.mkForce { };

  # Its own token and key, so that either can be revoked alone.
  services.setec-secrets.github-token.secret = lib.mkForce "github/deploy-giga/token";
  my.dev.ownSigningKey = true;

  # Offsite repo name on Jotta: opaque, nothing host-identifying on the
  # provider side.
  services.restic.jobs.jotta.targetHost = "b4af3099e21de22948628bd6f7fdba94";

  # Here, not as `--option`: nix ignores those from a user it does not trust, and
  # kradalby is not one.
  nix.settings = {
    # A system and its units say "never substitute", so every deploy would
    # build them again although the cache has them.
    always-allow-substitutes = true;
    # A path asked for before CI pushed it must not stay "missing".
    narinfo-cache-negative-ttl = 0;
  };

  # Every target is a tailnet name, and the tailnet proves which host answers.
  # An agent has no terminal to confirm a new key. A changed key still fails.
  programs.ssh.extraConfig = "StrictHostKeyChecking accept-new";

  users.users.root.openssh.authorizedKeys.keys = sshKeys.main ++ sshKeys.kradalby;
  users.users.kradalby = {
    openssh.authorizedKeys.keys = sshKeys.main ++ sshKeys.kradalby ++ sshKeys.work;
    linger = true;
  };
  security.sudo.extraRules = [
    {
      users = [ "kradalby" ];
      commands = [
        {
          command = "ALL";
          options = [ "NOPASSWD" ];
        }
      ];
    }
  ];

  environment.systemPackages = [ pkgs.incus ];

  home-manager.users.kradalby = {
    # A login brings the account's mail, calendar and files to every agent.
    my.ai.claude.disableClaudeAiConnectors = true;
    imports = [ ../../home/ac.nix ];
    my.packages.ai.codex = true;
    my.mcp = {
      hub = true;
      hubGroups = [
        "dev"
        "infra"
      ];
      # Direct, not through the hub: tsjit must see the device that asks.
      extraServers.tsjit.url = "https://tsjit.dalby.ts.net:8443/mcp";
    };
    # Each role is briefed from that repo's own .agents/skills/<role>/SKILL.md.
    my.ac.permagents = [
      {
        repo = "dotfiles";
        role = "deploy";
      }
      {
        repo = "dotfiles";
        role = "triage";
        model = "sonnet";
      }
    ];
    # infrastructure has no role: tofu is applied by hand, per module. It is
    # worked on continuously, so its agent stands beside the dotfiles agents.
    my.ac.mainSessions = [
      {
        repo = "infrastructure";
        session = "dotfiles";
        tab = "infra";
      }
    ];
    my.agents.extraInstructions = builtins.readFile ./agents.md;
  };

  system.stateVersion = "26.11";
}

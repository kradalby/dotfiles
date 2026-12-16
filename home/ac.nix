# Standing `ac` agents: role and main-checkout tabs that should always exist in
# rex. Each is a tab in the repo's rex session unless `session` says otherwise.
{
  config,
  pkgs,
  lib,
  ...
}:
let
  cfg = config.my.ac;
  ac = "${import ../pkgs/scripts/ac.nix { inherit pkgs; }}/bin/ac";
  placement = {
    session = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Rex session for the tab; null means the repo's name.";
    };
    tab = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Tab name; null means the role, or \"main\".";
    };
    model = lib.mkOption {
      type = lib.types.str;
      # Explicit, so a change to the global default never moves a standing agent.
      default = "opus";
      description = "Claude model alias passed as `claude --model`.";
    };
  };
  standing = map (
    a:
    let
      role = a.role or "";
    in
    {
      inherit (a) repo;
      inherit role;
      inherit (a) model;
      session = if a.session == null then a.repo else a.session;
      tab =
        if a.tab != null then
          a.tab
        else if role != "" then
          role
        else
          "main";
    }
  ) (cfg.permagents ++ cfg.mainSessions);
in
{
  options.my.ac.permagents = lib.mkOption {
    type = lib.types.listOf (
      lib.types.submodule {
        options = placement // {
          repo = lib.mkOption {
            type = lib.types.str;
            description = "Repository name under $GIT_ROOT (e.g. \"dotfiles\").";
          };
          role = lib.mkOption {
            type = lib.types.str;
            description = ''
              Role to run, matching `<repo>/.agents/skills/<role>/SKILL.md`.
            '';
          };
        };
      }
    );
    default = [ ];
    description = ''
      Long-lived role agents that should always exist, each a Claude tab named
      after the role. Empty by default: only the machine you actually deploy
      from wants these.
    '';
  };

  options.my.ac.mainSessions = lib.mkOption {
    type = lib.types.listOf (
      lib.types.submodule {
        options = placement // {
          repo = lib.mkOption {
            type = lib.types.str;
            description = "Repository name under $GIT_ROOT.";
          };
        };
      }
    );
    default = [ ];
    description = ''
      Repositories that should always have a Claude tab on their main worktree.
      Unlike a permagent: no role, no briefing.
    '';
  };

  config = lib.mkIf (cfg.permagents != [ ] || cfg.mainSessions != [ ]) {
    # A systemd user unit, so a darwin host would accept the options and
    # silently spawn nothing.
    assertions = [
      {
        assertion = pkgs.stdenv.hostPlatform.isLinux;
        message = "my.ac.permagents/mainSessions are Linux-only (systemd user unit)";
      }
    ];

    xdg.configFile."ac/standing.json".text = builtins.toJSON standing;

    # Rex clients can create or move tabs between switches.
    systemd.user.timers.ac-standing = {
      Timer = {
        OnStartupSec = "1min";
        OnUnitInactiveSec = "1min";
      };
      Install.WantedBy = [ "timers.target" ];
    };

    systemd.user.services.ac-standing = {
      Unit = {
        Description = "ac — ensure standing agent tabs exist";
      }
      // lib.optionalAttrs (config.services.rex.enable or false) {
        Requires = [ "rex.service" ];
        After = [ "rex.service" ];
      };
      Service = {
        Type = "oneshot";
        # Preserve sessions launched by older generations during migration.
        KillMode = "process";
        ExecStart = "${ac} standing";
        # Keep NixOS wrappers ahead of their non-setuid store binaries.
        Environment = [
          "PATH=/run/wrappers/bin:${config.home.profileDirectory}/bin:/run/current-system/sw/bin:/nix/var/nix/profiles/default/bin:/usr/bin:/bin"
          "HOME=${config.home.homeDirectory}"
          "SHELL=${pkgs.fish}/bin/fish"
        ];
      };
      Install.WantedBy = [ "default.target" ];
    };
  };
}

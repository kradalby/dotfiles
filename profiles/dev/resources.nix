# Keep a box shared by a person and a herd of agents responsive.
{ pkgs, ... }:
{
  zramSwap = {
    enable = true;
    memoryPercent = 25;
  };

  nix.settings = {
    # Defaults are cores = 0 and max-jobs = auto: one derivation may claim
    # every core and as many may run at once. That is memory demand nothing on
    # the dispatch side can restrain, on a box that is also an interactive
    # workstation running the agent herd.
    cores = 4;
    max-jobs = 4;
  };

  # Builders inherit this, so they get OOM-killed before the herd's panes (100).
  systemd.services.nix-daemon.serviceConfig.OOMScoreAdjust = 500;

  # Swap sits full here, so page cache is all that is left to reclaim, and
  # evicting it means re-reading every running binary: the box stalls while
  # earlyoom's default 10% still counts that cache as available.
  services.earlyoom.freeMemThreshold = 15;

  home-manager.users.kradalby = {
    # Go trims its build cache at 5 days with no size cap, and every worktree
    # the herd builds adds its own entries, so it outgrows the disk. Go
    # refreshes an entry's mtime on use, so age by mtime is safe mid-build.
    systemd.user.services.go-build-trim = {
      Unit = {
        Description = "Trim Go build cache entries unused for a day";
        ConditionPathIsDirectory = "%h/.cache/go-build";
      };
      Service = {
        Type = "oneshot";
        ExecStart = "${pkgs.findutils}/bin/find %h/.cache/go-build -type f -mmin +1440 -delete";
        Nice = 19;
        IOSchedulingClass = "idle";
      };
    };
    systemd.user.timers.go-build-trim = {
      Unit.Description = "Daily Go build cache trim";
      Timer = {
        OnCalendar = "daily";
        Persistent = true;
      };
      Install.WantedBy = [ "timers.target" ];
    };

    # Agents only clean at the edge, after a build already failed on a full
    # disk. Clean ahead of them. The limit sits above the script default so
    # the docker and nix steps stay rare: they can break a running build.
    systemd.user.services.disk-cleanup = {
      Unit.Description = "Free disk before agents run out";
      Service = {
        Type = "oneshot";
        ExecStart = "${
          import ../../pkgs/scripts/disk-cleanup.nix { inherit pkgs; }
        }/bin/disk-cleanup -y -f 90";
        # docker and nix-collect-garbage are the host's own.
        Environment = [ "PATH=/run/wrappers/bin:/run/current-system/sw/bin" ];
        # Exit 3 means "still full", which the disk alert already reports.
        SuccessExitStatus = 3;
        Nice = 19;
        IOSchedulingClass = "idle";
      };
    };
    systemd.user.timers.disk-cleanup = {
      Unit.Description = "Free disk before agents run out";
      Timer = {
        OnCalendar = "*:0/15";
        Persistent = true;
      };
      Install.WantedBy = [ "timers.target" ];
    };
  };
}

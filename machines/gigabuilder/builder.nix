{ config, pkgs, ... }:
{
  # gigabuilder as the garnix VM's remote x86_64 nix builder: it offloads
  # realisation here over SSH (incusbr0 is trusted, so no extra firewall rule),
  # builds in the sandbox, and populates the host store tsnixcache serves. The
  # nix-ssh build user + trusted key are shared with dev.oracfurt (aarch64).
  imports = [ ../../common/garnix-build-target.nix ];

  # Confine builds to cores 4-31, leaving 0-3 for the co-located garnix VM
  # (pinned there in ~/git/infrastructure). Without this, offloaded builds starve
  # the VM's vcpus and incus resets it (~80-min crash-loop under load).
  systemd.services.nix-daemon.serviceConfig.CPUAffinity = "4-31";

  # The VM lives in incus.service's cgroup, and offloaded builds are the largest
  # memory consumer on the box. A global OOM must not pick the qemu process: then
  # the builder kills the coordinator that dispatched the build, taking CI down
  # and cancelling every in-flight job across every repo. The limit on
  # build.slice (slices.nix) leaves the VM its memory.
  systemd.services.incus.serviceConfig = {
    ManagedOOMPreference = "avoid";
    OOMScoreAdjust = -500;
  };

  # Dev boxes offload builds here over Tailscale SSH (common/rnb-builders.nix),
  # and the daemon takes their unsigned inputs only from a trusted user. That is
  # close to root on this host, and an accepted cost, see gradient.md.
  nix.settings.trusted-users = [ "kradalby" ];

  # Scratch goes to the second disk, away from the store and the worn disk.
  # Nix refuses it if it or a parent is world-writable or a symlink.
  nix.settings.build-dir = "/var/lib/nix-build";
  # No unit may require this mount: tsnixcache needs the daemon, not the scratch
  # space. Without the disk the immutable directory below fails each build. The
  # daemon starts after the attempt, so no build begins below the mount.
  fileSystems."/var/lib/nix-build" = {
    device = "vmpool/data/nix-build";
    fsType = "zfs";
    options = [
      "zfsutil"
      "nofail"
      "x-systemd.before=systemd-tmpfiles-setup.service"
    ];
  };

  # sysinit.target, and so SSH and Tailscale, waits for each of these. A disk
  # that is present but does not answer would hold them forever: oneshots have no
  # start timeout, and `nofail` only covers a job that ends. The import gets
  # enough time to look for a missing disk and give up by itself.
  systemd.services.zfs-import-vmpool = {
    # A new ZFS package changes this unit. A stop would take the mounts with it
    # through Requires=, and so PostgreSQL and Gradient, in a live switch.
    restartIfChanged = false;
    serviceConfig = {
      TimeoutStartSec = "3min";
      TimeoutStopSec = "10s";
    };
  };
  systemd.services.zfs-mount.serviceConfig = {
    TimeoutStartSec = "1min";
    TimeoutStopSec = "10s";
  };
  # It sets up directories on this disk too.
  systemd.services.systemd-tmpfiles-setup.serviceConfig = {
    TimeoutStartSec = "3min";
    TimeoutStopSec = "10s";
  };
  # The same for a reboot. A stuck import of one pool holds a lock that the
  # commands for every pool need, so the healthy one can hang too.
  systemd.services.zfs-sync-vmpool.serviceConfig = {
    TimeoutStartSec = "1min";
    TimeoutStopSec = "10s";
  };
  systemd.services.zfs-sync-rpool.serviceConfig = {
    TimeoutStartSec = "1min";
    TimeoutStopSec = "10s";
  };

  # Bound what the builds themselves can take. Defaults are cores = 0 and
  # max-jobs = auto, which on this box means each derivation gets all 32 CPUs
  # and up to 32 run at once — memory demand no dispatch-side limit can restrain,
  # which is why capping garnix's build pool did not stop the OOM. The product
  # must fit the 28 cores CPUAffinity permits, and max-jobs must match the pool
  # size garnix dispatches with (machines/garnix/default.nix) or the extra
  # dispatch just queues here; change them together. Concurrency is worth more
  # than per-build parallelism because most derivations stall on fetches and
  # single-threaded phases long before they saturate 4 cores.
  nix.settings = {
    cores = 3;
    max-jobs = 9;
  };

  # Test databases sync every commit, and the builds then queue for flushes on
  # one consumer NVMe until CI times out. Everything in /nix can be rebuilt, so
  # do not wait. A crash loses the last seconds of /nix as a whole: ZFS commits
  # the Nix database and the store paths in write order, in the same dataset.
  # Stopping the unit restores the default, so a rollback undoes this.
  systemd.services.nix-dataset-async = {
    description = "Do not wait for synced writes on rpool/nix";
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${config.boot.zfs.package}/bin/zfs set sync=disabled rpool/nix";
      ExecStop = "${config.boot.zfs.package}/bin/zfs inherit sync rpool/nix";
    };
  };

  # Margin, not mechanism. The shield below is what moves the guest down the
  # list; this only widens the gap, so do not delete the shield believing this
  # covers it. Measured on the box: a 78MB Go builder at adj=0 scored 667 while
  # the 16GiB guest at adj=-500 scored 506 — oom_score is not the size ranking
  # badness(RSS) suggests, so rank by reading the actual scores, never by
  # reasoning from RSS. nix never rewrites oom_score_adj, so builds inherit this
  # from the daemon at fork.
  systemd.services.nix-daemon.serviceConfig.OOMScoreAdjust = 500;

  # And lower the side we are not. OOMScoreAdjust on incus.service reaches
  # incusd only: incus resets oom_score_adj on the qemu processes it spawns, so
  # the guest lands back at 0 and near the top of the victim list. Nothing
  # declarative reaches those processes, hence this.
  #
  # It exits non-zero when it finds no guest to protect. A protection that
  # quietly does nothing is worse than one that is visibly absent — that is the
  # exact trap that let the VM sit unprotected after a reboot.
  systemd.services.incus-guest-oom-shield = {
    description = "Keep incus guests off the OOM killer's shortlist";
    after = [ "incus.service" ];
    wants = [ "incus.service" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
    };
    script = ''
      shielded=0
      for pid in $(${pkgs.procps}/bin/pgrep -f qemu-system-x86_64 || true); do
        echo -500 > "/proc/$pid/oom_score_adj" && shielded=$((shielded + 1))
      done
      if [ "$shielded" -eq 0 ]; then
        echo "no incus guest qemu process found; guests are unprotected" >&2
        exit 1
      fi
      echo "shielded $shielded incus guest process(es)"
    '';
  };

  # The shield only holds until a guest restarts, which incus does on its own.
  # Re-assert it rather than trusting a single pass at boot.
  systemd.timers.incus-guest-oom-shield = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "2min";
      OnUnitActiveSec = "5min";
    };
  };
}

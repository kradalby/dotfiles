# Builds must not take the box down. Two top-level control groups split the
# host: core.slice holds what the fleet depends on, build.slice holds
# everything a build can grow. See gradient.md, "Builds must not take the box
# down".
{ config, lib, ... }:
let
  # A reservation holds only when every ancestor has one too, so the slice
  # reserves the sum of its members.
  core = {
    tsnixcache = 1024;
    nginx = 256;
  }
  // lib.optionalAttrs config.services.gradient.enable {
    gradient-server = 1024;
    postgresql = 1024;
  };
  mib = n: "${toString n}M";
in
{
  systemd.slices.core = {
    description = "Services the fleet depends on";
    sliceConfig = {
      MemoryMin = mib (lib.foldl' builtins.add 0 (lib.attrValues core));
      CPUWeight = 10000;
    };
  };

  systemd.slices.build = {
    description = "Builds, evaluations and CI jobs";
    sliceConfig = {
      # Installed RAM minus the ARC limit, a reserve for the rest of the host,
      # and the garnix VM. There is no MemoryHigh on purpose: it throttles every
      # member, and nix-daemon is one that tsnixcache needs. At the hard limit
      # the kernel kills a build instead.
      # Phase 3: 46G without the garnix VM.
      MemoryMax = "26G";
      CPUWeight = "idle";
      # Phase 3: remove, together with the CPUAffinity in builder.nix.
      AllowedCPUs = "4-31";
    };
  };

  systemd.services =
    lib.mapAttrs (_: memory: {
      serviceConfig = {
        Slice = "core.slice";
        MemoryMin = mib memory;
        OOMScoreAdjust = -900;
      };
    }) core
    // {
      nix-daemon.serviceConfig = {
        Slice = "build.slice";
        # A killed build must not stop the daemon with all other builds.
        OOMPolicy = "continue";
        Delegate = true;
      };

      # The way in when everything else is slow. It stays out of core.slice, so
      # a change to the slices never moves it.
      tailscaled.serviceConfig.OOMScoreAdjust = -900;
    };
}

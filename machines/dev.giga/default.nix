# Second dev box beside dev.ldn, on core.giga (IncusOS). Same role, none of
# dev.ldn's site duties: the standing agents, subnet routes and LAN-only
# bits stay there. ./README.md lists what is off until provisioned.
{ lib, ... }:
{
  imports = [
    ../../profiles/dev
    ../../common/incus-vm-giga.nix
  ];

  networking.hostName = "dev";

  # ARC cap for this guest's RAM (common/incus-zfs.nix).
  boot.kernelParams = [ "zfs.zfs_arc_max=8589934592" ];

  # Off by default on ZFS because the ARC reads as used memory. Here the cap
  # keeps that error small, and the agent herd needs the guard.
  services.earlyoom.enable = true;

  # No tag:gateway: it routes nothing.
  services.tailscale.tags = lib.mkForce [
    "tag:server"
    "tag:backup-client"
    "tag:dev"
  ];

  # Off until enrolled: each needs a key or peer entry only that tailnet or
  # its peers can grant.
  services.tailscales.sfiber.enable = lib.mkForce false;
  services.tailscales.headscale.enable = lib.mkForce false;
  services.syncthings.personal.enable = lib.mkForce false;

  # The disk is on a pool with no redundancy, so restic is the only copy of
  # anything not pushed. Offsite repo name on Jotta: opaque, nothing
  # host-identifying on the provider side.
  services.restic.jobs.jotta.targetHost = "d285c069cc970daa5bea235e39bbfddb";

  system.stateVersion = "26.11";
}

# Second dev box beside dev.ldn, on core.giga (IncusOS). Same role, none of
# dev.ldn's site duties: the standing agents, subnet routes and LAN-only
# bits stay there. ./README.md has the steps a rebuild needs.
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

  # Its own key: the profile's file is shared with gigabuilder and core.tjoda.
  age.secrets.headscale-sfiber-client-preauthkey.file = lib.mkForce ../../secrets/headscale-sfiber-dev-giga-preauthkey.age;

  # Agents here ask a person before they deploy or change something. Direct, not
  # through the hub: tsjit must see the device that asks.
  home-manager.users.kradalby.my.mcp.extraServers.tsjit.url = "https://tsjit.dalby.ts.net:8443/mcp";

  # The fleet runs what the cache signs, so only dev.ldn and CI may push.
  services.tsnixcache-client.watch.enable = lib.mkForce false;

  # Code only: no personal files on a rented box.
  services.syncthings.personal.enable = lib.mkForce false;

  # The disk is on a pool with no redundancy, so restic is the only copy of
  # anything not pushed. Offsite repo name on Jotta: opaque, nothing
  # host-identifying on the provider side.
  services.restic.jobs.jotta = {
    targetHost = "d285c069cc970daa5bea235e39bbfddb";
    serverPrune = true;
  };

  system.stateVersion = "26.11";
}

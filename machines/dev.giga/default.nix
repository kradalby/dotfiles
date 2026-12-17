# Second dev box beside dev.ldn, on core.giga (IncusOS). Same role, none of
# dev.ldn's site duties: the standing agents, subnet routes and LAN-only
# bits stay there.
{ lib, ... }:
{
  imports = [
    ../../profiles/dev
    ../../common/incus-vm-giga.nix
  ];

  networking.hostName = "dev";

  services.tailscale.tags = [ "tag:server" ];

  # Off until a headscale.kradalby.no key is minted for this host
  # (secrets/headscale-kradalby-dev-giga-preauthkey.age).
  services.tailscales.headscale.enable = lib.mkForce false;

  # The disk is on a pool with no redundancy, so restic is the only copy of
  # anything not pushed. Offsite repo name on Jotta: opaque, nothing
  # host-identifying on the provider side.
  services.restic.jobs.jotta.targetHost = "d285c069cc970daa5bea235e39bbfddb";

  system.stateVersion = "26.11";
}

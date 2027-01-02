# Be a remote nix build target for the self-hosted garnix VM (machines/garnix):
# garnix offloads realisation here over SSH as nix-ssh, builds in the sandbox,
# and the tsnixcache watch client pushes the outputs to the cache. Imported by
# gigabuilder (x86_64, reached over incusbr0) and dev.oracfurt (aarch64, over
# the tailnet). Single source for the trusted builder key so it can't drift.
{ config, ... }:
{
  imports = [ ./nix-ssh.nix ];

  users.users.nix-ssh.openssh.authorizedKeys.keys = [
    "command=\"${config.nix.package}/bin/nix-daemon --stdio\",restrict ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIB/gPdHyIXk4sq1+ZskMFEt2Kn1IDQU0k9sTolwl4UA2 garnix-remote-builder"
  ];
}

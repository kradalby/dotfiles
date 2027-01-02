# Let `rnb` on krair build here. The nix daemon there runs as root and cannot use
# the 1Password agent, so this key is a file without passphrase: nix-daemon only.
{ config, ... }:
{
  imports = [ ./nix-ssh.nix ];

  users.users.nix-ssh.openssh.authorizedKeys.keys = [
    "command=\"${config.nix.package}/bin/nix-daemon --stdio\",restrict ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEwKrPcbvgcVSvhqswX9NkzpBavm5HZCNt2oVXFL4FzV rnb@krair"
  ];
}

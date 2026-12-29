# VM on core.giga (IncusOS): the primary ts1p instance behind svc:setec. Its state
# is disposable, so nothing backs it up: the audit log, and a tailnet identity
# that a new single-use TS_AUTHKEY replaces. The node that joined first is
# primary, so after a loss re-join ldn too (README.md).
{ config, ... }:
let
  sshKeys = import ../../metadata/ssh.nix;
in
{
  imports = [
    ../../common/base.nix
    ../../common/incus-vm-giga.nix
    ../../common/systemd-exporter.nix
    ../../common/tailscale.nix
    ../../common/ts1p.nix
    ./tsjit.nix
  ];

  networking.hostName = "ts1p";

  # ARC cap for this guest's RAM (common/incus-zfs.nix).
  boot.kernelParams = [ "zfs.zfs_arc_max=268435456" ];

  services.tailscale.tags = [ "tag:server" ];

  users.users.root.openssh.authorizedKeys.keys = sshKeys.main ++ sshKeys.kradalby ++ sshKeys.work;
  users.users.kradalby.openssh.authorizedKeys.keys = sshKeys.main ++ sshKeys.kradalby ++ sshKeys.work;

  # Its own 1Password service account, so one revoked token leaves the other
  # instance working.
  age.secrets.ts1p-giga-env.file = ../../secrets/ts1p-giga-env.age;
  services.ts1p = {
    hostname = "setec-giga";
    service = "setec";
    environmentFile = config.age.secrets.ts1p-giga-env.path;
  };
  # The file's path never changes, so a new token would not restart it.
  systemd.services.ts1p.restartTriggers = [ config.age.secrets.ts1p-giga-env.file ];

  system.stateVersion = "26.11";
}

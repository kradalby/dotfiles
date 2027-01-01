# Gateway VM on core.giga (IncusOS), routes IPv4; see ../core.giga/README.md.
{ lib, ... }:
let
  net = builtins.fromJSON (builtins.readFile ./network.json);
  sshKeys = import ../../metadata/ssh.nix;
in
{
  imports = [
    ../../common/base.nix
    ../../common/incus.nix
    ../../common/systemd-exporter.nix
    ../../common/tailscale.nix
    ./landing.nix
    ./mail.nix
    ./network.nix
    ./proxy.nix
  ];

  networking = {
    hostName = "gw";
    domain = "giga.fap.no";
  };

  services.tailscale = {
    # network.nix decides what exit users reach.
    exitNode = true;
    # tag:relay carries the tailscale.com/cap/relay grant.
    tags = [
      "tag:relay"
      "tag:server"
      "tag:smtp"
    ];
    # mkForce, not an append: tailscale set rejects a repeated flag, so the
    # common defaults cannot be overridden one by one. A gateway whose segments
    # are not on the tailnet advertises no routes to them and must not pick up
    # tailnet routes over its own segments.
    extraSetFlags = lib.mkForce [
      "--ssh=true"
      "--accept-dns=true"
      "--accept-routes=false"
      "--advertise-exit-node=true"
      "--advertise-connector=false"
      "--webclient=true"
      "--hostname=gw-giga"
    ];
    # Peer Relay; network.nix opens it on the WAN only.
    relayServerPort = net.relay_port;
  };

  users.users.root.openssh.authorizedKeys.keys = sshKeys.main ++ sshKeys.kradalby ++ sshKeys.work;
  users.users.kradalby.openssh.authorizedKeys.keys = sshKeys.main ++ sshKeys.kradalby ++ sshKeys.work;

  system.stateVersion = "26.05";
}

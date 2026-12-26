# Mail VM on core.giga (IncusOS); see ./README.md.
{ lib, ... }:
let
  sshKeys = import ../../metadata/ssh.nix;
in
{
  imports = [
    ../../common/base.nix
    ../../common/incus-zfs.nix
    ../../common/systemd-exporter.nix
    ../../common/tailscale.nix

    ./network.nix
    ./relay.nix
    ./restic.nix
    ./restore-test.nix
    ./stalwart.nix
    ./storage.nix
  ];

  networking = {
    hostName = "mail";
    domain = "giga.fap.no";
  };

  # Own join key and tag: the most critical host gets grants for exactly its
  # flows, not tag:server's.
  age.secrets.tailscale-preauthkey.file = lib.mkForce ../../secrets/mail-giga-tskey.age;
  services.tailscale = {
    tags = [ "tag:mail" ];
    # Neither a router nor a subnet client; replaces the fleet's
    # exit-node/connector defaults. mkForce: tailscale set rejects a repeated flag.
    useRoutingFeatures = lib.mkForce "none";
    extraSetFlags = lib.mkForce [
      "--ssh=true"
      "--accept-dns=true"
      "--accept-routes=false"
      "--advertise-exit-node=false"
      "--advertise-connector=false"
      "--webclient=false"
      "--hostname=mail-giga"
    ];
    # TUN hands Stalwart the client's own address, which allowedIps needs; a proxy hides it.
    services.stalwart.endpoints."*" = "TUN";
  };

  mail = {
    publicListeners = true;
    inboundSmtp = true;
  };

  # Fleet mail goes through gw.giga, which trusts this host only while the relay is on (relay.nix).
  services.nullmailer.enable = lib.mkForce false;
  services.rex.loginServer.enable = false;
  # LLDP frames bypass the inet firewall, and there is no trusted LAN to
  # announce this host on.
  services.lldpd.enable = lib.mkForce false;

  users.users.root.openssh.authorizedKeys.keys = sshKeys.main ++ sshKeys.kradalby ++ sshKeys.work;
  users.users.kradalby.openssh.authorizedKeys.keys = sshKeys.main ++ sshKeys.kradalby ++ sshKeys.work;

  system.stateVersion = "26.11";
}

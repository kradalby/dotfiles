{ config, lib, ... }:
{
  # Disposable Incus guest running Hermes Agent as an untrusted, unprivileged
  # user. Operational docs live in ./README.md.
  imports = [
    ../../common/base.nix
    ../../common/incus.nix
    ../../common/systemd-exporter.nix
    ../../common/tailscale.nix
    ../../modules/tailremote.nix

    ./desktop.nix
    ./hermes.nix
    ./restic.nix
    ./tsfido.nix
  ];

  networking = {
    hostName = "hermes";
    domain = "fap.no";
    # core-giga `agent` segment: fixed DHCPv4/DHCPv6 leases from Incus.
    interfaces.${config.my.lan}.useDHCP = true;
    # The NIC's ipv6_filtering admits only the leased address.
    tempAddresses = "disabled";
  };

  # Own tag:assistant join key instead of the fleet key (secrets.nix).
  age.secrets.tailscale-preauthkey.file = lib.mkForce ../../secrets/hermes-tskey.age;

  # The stock Incus image leaves root with an empty password, and mutable
  # users keep that shadow entry across switches. Immutable resets it to locked.
  users.mutableUsers = false;

  # Reached over Tailscale SSH only; the bridge needs neither.
  services.openssh.openFirewall = lib.mkForce false;
  networking.firewall.allowedUDPPortRanges = lib.mkForce [ ];
  # No tag:smtp grant, so mail would only queue forever.
  services.nullmailer.enable = lib.mkForce false;

  # Fleet Rex login surface has no business on an untrusted host.
  services.rex.loginServer.enable = false;

  services.tailscale = {
    # bk-hermes: its own restic repos (restic.nix).
    tags = [
      "tag:assistant"
      "tag:bk-hermes"
    ];
    # An untrusted agent must not route for the tailnet or reach subnets, and
    # needs no web client; replaces the fleet's exit-node/connector defaults.
    useRoutingFeatures = lib.mkForce "none";
    extraSetFlags = lib.mkForce [
      "--ssh=true"
      "--accept-dns=true"
      "--accept-routes=false"
      "--advertise-exit-node=false"
      "--advertise-connector=false"
      "--webclient=false"
      "--hostname=hermes"
    ];
  };

  system.stateVersion = "26.05";
}

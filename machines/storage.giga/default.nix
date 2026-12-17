# S3 (garage) site on core.giga (IncusOS); plan in ./README.md.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  sshKeys = import ../../metadata/ssh.nix;
in
{
  imports = [
    ../../common/base.nix
    ../../common/incus.nix
    ../../common/systemd-exporter.nix
    ../../common/tailscale.nix
    ../../common/garage.nix
  ];

  networking = {
    hostName = "storage";
    domain = "giga.fap.no";
    # The host hands out fixed DHCPv4/DHCPv6 leases.
    interfaces.${config.my.lan}.useDHCP = true;
    # The NIC's IPv6 filter admits only the leased address.
    tempAddresses = "disabled";
  };

  # The host matches the fixed v6 lease on the MAC, which only a link-layer
  # DUID carries.
  systemd.network.config.dhcpV6Config.DUIDType = "link-layer";

  # Management is tailnet-only: nothing opens on the segment.
  services.openssh.openFirewall = lib.mkForce false;
  networking.firewall.allowedUDPPortRanges = lib.mkForce [ ];

  services.tailscale.tags = [
    "tag:server"
    "tag:storage"
  ];

  # The two garage sites share no secrets.
  age.secrets.garage.file = lib.mkForce ../../secrets/garage-giga.age;

  # Incus attaches the volume as disk device `data`. nofail keeps the guest
  # reachable if it is missing; garage then refuses to start (below).
  fileSystems."/storage" = {
    device = "/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_incus_data";
    fsType = "ext4";
    autoFormat = true;
    options = [ "nofail" ];
  };

  # Meta and data share one volume so a single Incus snapshot covers both.
  services.garage.settings = {
    metadata_dir = "/storage/garage/meta";
    data_dir = "/storage/garage/data";
  };

  # Without the volume garage would initialise an empty store on the root disk
  # and serve it on the VIP. Assert (not Condition) so it lands in `failed`.
  systemd.services.garage = {
    unitConfig.AssertPathIsMountPoint = "/storage";
    # Root ExecStartPre runs after the assert, so the dirs cannot land on the
    # wrong filesystem (tmpfiles would create them at boot regardless).
    serviceConfig.ExecStartPre = [
      "+${pkgs.writeShellScript "garage-dirs" ''
        install -d -m 0750 -o garage -g garage /storage/garage /storage/garage/meta /storage/garage/data
      ''}"
    ];
  };

  # Pinned so the Incus volume snapshot can be scheduled just after it.
  systemd.timers.garage-meta-snapshot.timerConfig.OnCalendar = "*-*-* 02:30:00 UTC";

  users.users.root.openssh.authorizedKeys.keys = sshKeys.main ++ sshKeys.kradalby ++ sshKeys.work;
  users.users.kradalby.openssh.authorizedKeys.keys = sshKeys.main ++ sshKeys.kradalby ++ sshKeys.work;

  system.stateVersion = "26.11";
}

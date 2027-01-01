{
  config,
  lib,
  pkgs,
  ...
}:
{
  imports = [
    ../../common/base.nix
    ../../profiles/server.nix
    ../../common/tailscale.nix
    ../../common/zfs.nix # zfs exporter + forceImportRoot (scrub/ARC tuned inline below)

    ./hardware-configuration.nix
    ./networking.nix # wan0 + static public IP + base firewall
    ./incus.nix # VM host
    ./cache.nix # tsnixcache binary cache
    ./sfiber-roots.nix # keeps sfiber releases in that cache
    ./web.nix # nginx TLS terminator + ACME
    ./builder.nix # remote nix builder for the garnix VM and the dev boxes
    ./slices.nix # control groups: builds must not take the box down
    ./gradient.nix # CI for private repos, see gradient.md
    ./mail.nix # fleet outbound SMTP relay (smtp.fap.no -> gigahost)
    ./restic.nix # offsite backup
  ];

  networking.hostName = "gigabuilder";
  networking.domain = "fap.no";

  # hostId is mandatory for ZFS and must stay stable. The pools use ZFS 2.4
  # feature flags, so pinning nixpkgs below 26.05 makes the root pool unimportable
  # and the box unbootable (recover via installer + `zpool import -f rpool`).
  networking.hostId = "8425e349";
  boot.supportedFilesystems = [ "zfs" ];
  boot.loader.systemd-boot = {
    enable = true;
    configurationLimit = 10;
  };
  boot.loader.efi.canTouchEfiVariables = true;
  services.zfs.autoScrub.enable = true;
  # Cap ZFS ARC (default 50% RAM is too greedy on a VM host). Evictable read
  # cache, so a ceiling not a reservation — tune if VMs get squeezed.
  boot.kernelParams = [ "zfs.zfs_arc_max=8589934592" ]; # 8 GiB

  # Third tailnet on top of common/tailscale.nix: the sfiber headscale
  # (userspace, no TUN conflict).
  age.secrets.headscale-sfiber-client-preauthkey.file = ../../secrets/headscale-sfiber-client-preauthkey.age;
  services.tailscales.sfiber = {
    enable = true;
    authKeyFile = config.age.secrets.headscale-sfiber-client-preauthkey.path;
    extraUpFlags = [ "--login-server=https://headscale.sandefjordfiber.no" ];
    # Logtail goes to Tailscale Inc, which does not run this tailnet.
    disableUpstreamLogging = true;
    extraSetFlags = [ "--hostname=gigabuilder" ];
  };

  services.tailscale = {
    advertiseRoutes = [ "10.68.0.0/16" ]; # the VM subnet
    tags = [
      # For pushgateway, which tag:server is explicitly denied.
      "tag:backup-client"
      "tag:builder"
      "tag:incus"
      "tag:server"
      "tag:smtp"
    ];
  };

  # Trust the VM bridge; open 41641 so tailscale connects directly, not via DERP.
  networking.firewall = {
    trustedInterfaces = [ "incusbr0" ];
    allowedUDPPorts = [ 41641 ];
  };

  # See metadata/smartctl.nix (shared with the SmartctlDiskMissing alert count).
  monitoring.smartctl.devices = (import ../../metadata/smartctl.nix).gigabuilder;

  system.stateVersion = "25.11";
}

# Incus VM image with a ZFS root, for new guests. The pool layout is the
# contract in common/incus-zfs.nix; import and smoke test are in
# machines/core.giga/README.md.
{ nixpkgs }:
let
  inherit (nixpkgs) lib;

  system = lib.nixosSystem {
    system = "x86_64-linux";
    modules = [
      (
        {
          config,
          lib,
          modulesPath,
          ...
        }:
        {
          imports = [
            (modulesPath + "/virtualisation/lxc-image-metadata.nix")
            ../common/incus-zfs.nix
          ];

          # Declared by common/network.nix, which the image leaves out: it
          # ignores DNS from DHCP, and the image has no other resolver.
          options.my.lan = lib.mkOption { type = lib.types.str; };

          config = {
            # As the stock images:nixos VM. The agent talks over vsock and
            # does not need it; it gives `incus list` an address and the
            # guest a resolver until its own config takes over.
            systemd.network = {
              enable = true;
              networks."50-enp5s0" = {
                matchConfig.Name = "enp5s0";
                networkConfig = {
                  DHCP = "ipv4";
                  IPv6AcceptRA = true;
                };
                linkConfig.RequiredForOnline = "routable";
              };
            };
            # For the host keys agenix needs, and the root authorized_keys
            # Incus pushes. Closed on the segment like every giga guest.
            services.openssh = {
              enable = true;
              openFirewall = false;
              settings = {
                PasswordAuthentication = false;
                KbdInteractiveAuthentication = false;
              };
            };

            # The build VM has no EFI variables; bootctl still installs the
            # removable-media loader, which is what boots.
            boot.loader.efi.canTouchEfiVariables = lib.mkForce false;
            # For the image's own boots; each guest sizes its own.
            boot.kernelParams = [ "zfs.zfs_arc_max=536870912" ];

            system.stateVersion = config.system.nixos.release;
          };
        }
      )
    ];
  };
  inherit (system) config pkgs;

  # Upstream partitions the ESP without the esp flag, and bootctl install
  # refuses a partition that is not typed as one.
  upstream = builtins.readFile "${nixpkgs}/nixos/lib/make-single-disk-zfs-image.nix";
  anchor = "align-check optimal 2 ";
  builder =
    assert lib.assertMsg
      (lib.length (lib.splitString anchor upstream) == 2 && !lib.hasInfix "esp on" upstream)
      "make-single-disk-zfs-image.nix changed upstream: recheck the ESP flag fix in images/incus-zfs.nix";
    builtins.toFile "make-single-disk-zfs-image.nix" (
      lib.replaceStrings [ anchor ] [ "set 2 esp on ${anchor}" ] upstream
    );

  disk = import builder {
    inherit config lib pkgs;
    name = "nixos-zfs";
    format = "qcow2-compressed";
    bootSize = 1024;
    rootSize = 4096;
    rootPoolName = "rpool";
    rootPoolProperties = {
      ashift = "12";
      autoexpand = "on";
      autotrim = "on";
    };
    rootPoolFilesystemProperties = {
      acltype = "posixacl";
      atime = "off";
      compression = "zstd";
      dnodesize = "auto";
      mountpoint = "legacy";
      xattr = "sa";
    };
    datasets = {
      "rpool/root".mount = "/";
      "rpool/nix".mount = "/nix";
      "rpool/data".properties = {
        canmount = "off";
        mountpoint = "none";
      };
    };
    includeChannel = false;
  };
in
pkgs.linkFarm "incus-zfs-image-${config.system.nixos.release}" [
  {
    name = "disk.qcow2";
    path = "${disk}/nixos.root.qcow2";
  }
  {
    name = "metadata.tar.xz";
    path = "${config.system.build.metadata}/${config.image.filePath}";
  }
]
// {
  # A minimal guest of the same config under another name, for the smoke test.
  smoke =
    (system.extendModules { modules = [ { networking.hostName = "zfs-smoke"; } ]; })
    .config.system.build.toplevel;
}

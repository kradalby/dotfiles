# An Incus VM whose root is ZFS, started from the incus-zfs-image package
# (images/incus-zfs.nix). The image imports this module too, so the pool the
# image creates and the config a guest switches to cannot drift. Only for new
# guests: an ext4 guest that imports this will not boot.
#
# Contract, relied on by every guest that imports this:
#
# - Root pool `rpool`: ashift=12 autoexpand=on autotrim=on; filesystems
#   compression=zstd atime=off xattr=sa acltype=posixacl dnodesize=auto.
#   `rpool/root` is /, `rpool/nix` is /nix (legacy mounts); the ESP is by label.
# - Growing the Incus root disk and restarting grows the partition and the
#   pool (services.zfs.expandOnBoot). There is no growpart.
# - Service state: one dataset per service, `rpool/data/<svc>`, created by
#   hand with its ZFS mountpoint set to the service's own state directory:
#     zfs create -o mountpoint=/var/lib/<svc> rpool/data/<svc>
#   `rpool/data` itself is canmount=off mountpoint=none. sanoid is the only
#   snapshot producer under `rpool/data`, and the guest declares each
#   dataset's policy itself (`services.sanoid.datasets."rpool/data/<svc>"`);
#   this module sets none. A backup never reads a live dataset, on any pool.
#   How it mounts the snapshot is the guest's choice; on a second pool, so
#   is who takes it.
# - ARC: each guest caps it with `zfs.zfs_arc_max=<bytes>` in
#   boot.kernelParams, sized to its RAM. This module cannot know the RAM, so
#   it only asserts the cap is there.
# - A second pool sits on its own Incus block device, and the Incus device
#   name is the pool name and the mount root: device `storage` is
#   /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_incus_storage, pool `storage`,
#   mounted at /storage. Create it once by hand, never with -f, and record the
#   command in the machine module:
#     zpool create -o ashift=12 -o autoexpand=on -o autotrim=on \
#       -O compression=zstd -O atime=off -O xattr=sa -O acltype=posixacl \
#       -O dnodesize=auto -O mountpoint=/storage \
#       storage /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_incus_storage
#   Import it with `boot.zfs.extraPools = [ "storage" ];`. Boot continues
#   when it is missing, so its consumers must fail without it, not skip: a
#   unit skipped by a Condition never reaches `failed`, and nothing alerts.
{ config, lib, ... }:
{
  imports = [
    ./incus.nix
    ./zfs.nix
  ];

  boot.supportedFilesystems = [ "zfs" ];
  # A root pool that does not import stops in the initrd, before the agent;
  # `incus console`, the serial port, is then the only place its error shows.
  boot.kernelParams = [
    "console=tty1"
    "console=ttyS0"
  ];
  # Root is locked, so without this the initrd rescue shell refuses and a
  # pool that does not import cannot be repaired from the console. Only Incus
  # admins reach that console, and they can read the disk anyway.
  boot.initrd.systemd.emergencyAccess = true;
  # Partition UUIDs exist for every pool member on any bus; by-id names
  # depend on how the disk is attached.
  boot.zfs.devNodes = "/dev/disk/by-partuuid";

  # One hostid for the image and every guest, so a data pool never sees it
  # change and imports without force.
  networking.hostId = "8e7a1c00";

  fileSystems = {
    "/" = lib.mkForce {
      device = "rpool/root";
      fsType = "zfs";
    };
    "/nix" = {
      device = "rpool/nix";
      fsType = "zfs";
    };
  };

  # growpart works on ext4 roots; ZFS grows its own partition.
  boot.growPartition = lib.mkForce false;
  systemd.services.growpart.enable = false;
  services.zfs.expandOnBoot = "all";

  assertions = [
    {
      assertion = lib.any (
        p: builtins.match "zfs\\.zfs_arc_max=[1-9][0-9]*" p != null
      ) config.boot.kernelParams;
      message = "incus-zfs: set boot.kernelParams zfs.zfs_arc_max=<bytes> for this guest's RAM.";
    }
  ];
}

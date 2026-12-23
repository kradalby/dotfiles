{ ... }:
{
  # A mount unit that the containers, Litestream and restic require, so none of
  # them runs on the root filesystem. nofail: the host boots without it.
  fileSystems."/var/lib/headscales" = {
    device = "rpool/data/headscales";
    fsType = "zfs";
    options = [
      "zfsutil"
      "nofail"
    ];
  };
}

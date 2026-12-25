{ ... }:
{
  imports = [ ../../common/sanoid-exporter.nix ];

  # 8 GiB guest: the rest goes to Stalwart's RocksDB cache and the page cache.
  boot.kernelParams = [ "zfs.zfs_arc_max=${toString (2 * 1024 * 1024 * 1024)}" ];

  # A real mount unit: Stalwart's StateDirectory requires it, so it never
  # starts on the root filesystem. nofail: boot goes on without it.
  fileSystems."/var/lib/stalwart" = {
    device = "rpool/data/stalwart";
    fsType = "zfs";
    options = [
      "zfsutil"
      "nofail"
    ];
  };

  # Encrypted: the key is only in setec, fetched on every boot.
  services.zfs-setec."rpool/data/stalwart" = "stalwart/giga/zfs-key";
  # The module sets this too, but only while it has an entry. Without it the
  # next boot asks for the key on the console, forever.
  boot.zfs.requestEncryptionCredentials = [ ];

  # The mount alone is no proof: ZFS may have mounted a plain dataset by itself.
  systemd.services.zfs-key-rpool-data-stalwart = {
    requiredBy = [ "stalwart.service" ];
    before = [ "stalwart.service" ];
  };

  # A dump would put mail on the plain root.
  systemd.services.stalwart.serviceConfig.LimitCORE = 0;

  # Every period is set, or sanoid's template adds daily and monthly ones.
  services.sanoid = {
    enable = true;
    datasets."rpool/data/stalwart" = {
      autosnap = true;
      autoprune = true;
      hourly = 48;
      daily = 0;
      monthly = 0;
      yearly = 0;
    };
  };
}

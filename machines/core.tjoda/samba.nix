{ pkgs, ... }:
let
  # Files land as storage:storage so whatever serves hugin can read them.
  pictureShare = path: {
    inherit path;
    browsable = "yes";
    public = "no";
    writeable = "yes";
    "valid users" = "kradalby";
    "force user" = "storage";
    "force group" = "storage";
    # create mask only caps what the client asks for, and macOS asks for 0600.
    # Without the force mode, hugin cannot read the originals it symlinks to.
    "create mask" = "0755";
    "force create mode" = "0644";
    "directory mask" = "0775";
  };
in
{
  imports = [
    ../../common/samba-base.nix
    ../../common/samba-storage.nix
  ];

  services.samba = {
    settings = {
      TimeMachineKristine = {
        path = "/srv/tm-kristine";
        "valid users" = "kristine";
        browsable = "yes";
        writeable = "yes";
        "fruit:time machine" = "yes";
        # ZFS reports the live quota directly. Refuse the boot disk if the mount is missing.
        preexec = "${pkgs.util-linux}/bin/findmnt -rn -S storage/timemachine-kristine -M /srv/tm-kristine";
        "preexec close" = "yes";
      };

      # Ownership is set by hand: a tmpfiles rule would recreate these on the
      # boot SSD when a `nofail` mount is missing.
      album = pictureShare "/pictures/album";
      hugin = pictureShare "/pictures/hugin";
    };
  };
}

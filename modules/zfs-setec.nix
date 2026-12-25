# ZFS datasets that unlock at boot with a key from setec. The key goes from the
# tailnet into the kernel through a pipe and never to disk, which is why this
# does not use setec-secrets.nix: that one keeps a copy in /var/lib.
#
# Access is the host's tailnet identity, and that lies on the unencrypted root.
# So a stolen disk or an old snapshot can still fetch the key until the node is
# removed from the tailnet or loses its grant. That off switch is what this
# buys; it does not protect against root on the running host or its hypervisor.
#
# Once per dataset, with the key in setec first and a grant for this host to
# `get` it. The key is 64 hex characters, named <service>/<site>/zfs-key:
#
#   head -c 32 /dev/urandom | basenc --base16 -w0 | setec put <secret>
#   setec get <secret> | zfs create -u -o encryption=aes-256-gcm \
#     -o keyformat=hex -o keylocation=prompt -o canmount=noauto \
#     -o mountpoint=/var/lib/<svc> rpool/data/<svc>
#
# noauto leaves the mount to systemd. Without it zfs-mount.service mounts a plain
# dataset of that name, and the mount is no proof of a key. So the service also
# waits for the key unit itself, which the host sets on that unit:
#
#   systemd.services.zfs-key-rpool-data-<svc> = {
#     requiredBy = [ "<svc>.service" ];
#     before = [ "<svc>.service" ];
#   };
#
# The dataset needs a `fileSystems` entry with `nofail`: tailscaled starts
# after local-fs.target, so a mount that target waits for never gets its key.
#
# Until the key arrives the service waits and the boot does not finish; a deploy
# in that state reports the key unit as failed. Removing an entry unmounts the
# dataset and stops the service on it.
#
# By default NixOS asks for every ZFS key at boot, for a root pool on the console
# and forever. The setting below stops that, but goes away with the last entry.
# So the host sets `boot.zfs.requestEncryptionCredentials = [ ]` itself, for as
# long as the dataset is encrypted. Do not boot a generation without it.
{
  config,
  lib,
  pkgs,
  utils,
  ...
}:
let
  cfg = config.services.zfs-setec;
  mounts = dataset: lib.filter (fs: fs.device == dataset) (lib.attrValues config.fileSystems);
in
{
  options.services.zfs-setec = lib.mkOption {
    default = { };
    example = {
      "rpool/data/app" = "app/zfs-key";
    };
    description = "Encrypted ZFS datasets, each with the setec secret that holds its key.";
    type = lib.types.attrsOf lib.types.str;
  };

  config = lib.mkIf (cfg != { }) {
    assertions = lib.mapAttrsToList (dataset: _: {
      assertion = mounts dataset != [ ] && lib.all (fs: lib.elem "nofail" fs.options) (mounts dataset);
      message = "services.zfs-setec: ${dataset} needs a fileSystems entry with the nofail option.";
    }) cfg;

    # The default asks for every key when the pool is imported. For a root pool
    # that is the initrd, which would wait there forever. A host adds the
    # datasets that NixOS itself should unlock.
    boot.zfs.requestEncryptionCredentials = [ ];

    systemd.services =
      lib.mapAttrs' (
        dataset: secret:
        let
          units = map (fs: "${utils.escapeSystemdPath fs.mountPoint}.mount") (mounts dataset);
        in
        lib.nameValuePair "zfs-key-${utils.escapeSystemdPath dataset}" {
          description = "Load the ZFS key of ${dataset} from setec";
          requiredBy = units;
          # A deploy to a mounted dataset starts it too, not only the next boot.
          wantedBy = [ "multi-user.target" ];
          before = units;
          wants = [ "network-online.target" ];
          after = [
            "network-online.target"
            "tailscaled.service"
            "zfs-import.target"
          ];
          # A deploy must not stop the unit: that takes the mount and the service down.
          restartIfChanged = false;
          startLimitIntervalSec = 0;
          path = [
            config.boot.zfs.package
            pkgs.setec
          ];
          environment.SETEC_SERVER = lib.mkDefault "https://setec.dalby.ts.net";
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            TimeoutStartSec = 60;
            Restart = "on-failure";
            RestartSec = 15;
            # The mount and the service behind it keep waiting instead of failing,
            # so they start by themselves once setec answers. The unit never fails:
            # SystemdUnitActivatingTooLong is the alert.
            RestartMode = "direct";
            # A dump would put the key on disk.
            LimitCORE = 0;
          };
          script = ''
            set -o pipefail
            dataset=${lib.escapeShellArg dataset}
            root=$(zfs get -Ho value encryptionroot "$dataset")
            if [ "$root" != "$dataset" ]; then
              echo "$dataset has no key of its own: it is plain, or uses its parent's" >&2
              exit 1
            fi
            [ "$(zfs get -Ho value keystatus "$dataset")" = available ] \
              || setec get ${lib.escapeShellArg secret} | zfs load-key -L prompt "$dataset"
          '';
        }
      ) cfg
      # A key that no longer fits would else show only at the next reboot, too late
      # to copy the data. ServiceFailed reports it.
      // lib.mapAttrs' (
        dataset: secret:
        lib.nameValuePair "zfs-key-check-${utils.escapeSystemdPath dataset}" {
          description = "Check that the key in setec opens ${dataset}";
          startAt = "daily";
          path = [
            config.boot.zfs.package
            pkgs.setec
          ];
          environment.SETEC_SERVER = lib.mkDefault "https://setec.dalby.ts.net";
          serviceConfig = {
            Type = "oneshot";
            TimeoutStartSec = 60;
            LimitCORE = 0;
          };
          # -n only checks, also while the dataset is in use.
          script = ''
            set -o pipefail
            setec get ${lib.escapeShellArg secret} | zfs load-key -n -L prompt ${lib.escapeShellArg dataset}
          '';
        }
      ) cfg;
  };
}

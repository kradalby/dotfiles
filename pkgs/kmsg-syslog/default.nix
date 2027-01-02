{
  lib,
  buildGoModule,
  runCommand,
  writeText,
  stdenv,
}:
let
  kmsg-syslog = buildGoModule {
    pname = "kmsg-syslog";
    version = "0.1.0";

    src = lib.fileset.toSource {
      root = ./.;
      fileset = lib.fileset.fileFilter (f: f.hasExt "go" || f.name == "go.mod") ./.;
    };

    vendorHash = null;

    env.CGO_ENABLED = 0;

    # An Incus container image with this program as its only file.
    passthru.image =
      runCommand "kmsg-syslog-image.tar.gz"
        {
          metadata = writeText "metadata.yaml" ''
            architecture: ${stdenv.hostPlatform.linuxArch}
            creation_date: 1
            properties:
              description: kmsg-syslog
          '';
        }
        ''
          mkdir -p rootfs/{sbin,dev,proc,sys,etc,run,tmp}
          cp $metadata metadata.yaml
          cp ${kmsg-syslog}/bin/kmsg-syslog rootfs/sbin/init
          tar --sort=name --mtime=@1 --owner=0 --group=0 --numeric-owner -czf $out metadata.yaml rootfs
        '';

    meta = {
      description = "Send the kernel log to syslog without touching a disk";
      license = lib.licenses.eupl12;
      mainProgram = "kmsg-syslog";
      platforms = lib.platforms.linux;
    };
  };
in
kmsg-syslog

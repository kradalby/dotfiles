{ config, ... }:
let
  paths = [
    "/etc/nixos"
    "/var/lib/zigbee2mqtt"
    # HomeKit pairing keys — losing these means re-pairing every accessory.
    "/var/lib/nefit-homekit"
    "/var/lib/tasmota-homekit"
    "/var/lib/z2m-homekit"
  ];

  mkJob = site: {
    enable = true;
    inherit site paths;
    secret = "restic-home-ldn-token";
  };
in
{
  services.restic.jobs = {
    tjoda = mkJob "tjoda";
    # Through tsrestic on storage.ldn, which refuses to delete. No prune until
    # the rest-server on the same files is off: it knows no hold.
    ldn = mkJob "ldn" // {
      repository = "rest:http://tsrestic-ldn.dalby.ts.net/ldn/home.ldn.fap.no/";
      pruneOpts = [ ];
    };
    # Offsite through tsrestic on storage.giga (no Jotta credentials here), which
    # refuses to delete: it prunes by its own rules when this host asks. The repo
    # name is opaque: house convention, nothing host-identifying on the provider
    # side.
    jotta = mkJob "jotta" // {
      repository = "rest:http://restic-giga.dalby.ts.net/jotta/bd1468c246bc9f509f8f423c32e86811/";
      pruneOpts = [ ];
      serverPrune = true;
      # Jotta egress is paid/slow: verify metadata only, monthly. The REST
      # repos get the read-data checks.
      check = {
        args = [ ];
        interval = "monthly";
      };
    };
  };
}

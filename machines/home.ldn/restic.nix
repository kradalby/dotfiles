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
    ldn = mkJob "ldn";
    # Offsite through tsrestic on storage.giga (no Jotta credentials here), which
    # refuses to delete: it prunes by its own rules when this host asks. The repo
    # name is opaque: house convention, nothing host-identifying on the provider
    # side.
    jotta = mkJob "jotta" // {
      repository = "rest:http://restic-giga.dalby.ts.net/jotta/bd1468c246bc9f509f8f423c32e86811/";
      pruneOpts = [ ];
      # TODO: turn on once tsrestic holds on to the list of snapshots during a prune.
      # Until then a wrong list from Jotta could cost all data of the repository.
      serverPrune = false;
      # Jotta egress is paid/slow: verify metadata only, monthly. The REST
      # repos get the read-data checks.
      check = {
        args = [ ];
        interval = "monthly";
      };
    };
  };
}

{ config, lib, ... }:
let
  secret = "restic-headscale-giga-token";

  mkJob = site: {
    enable = true;
    inherit site secret;
    paths = [ "/var/lib/headscales" ];
    # Litestream has the databases: a hot copy of one is not consistent.
    # .promote holds old ones (litestream-promote).
    extraConfig.exclude = [
      "/var/lib/headscales/*/db.sqlite"
      "/var/lib/headscales/*/db.sqlite-*"
      "/var/lib/headscales/*/.db.sqlite-litestream"
      "/var/lib/headscales/.promote"
    ];
  };
in
{
  # With no instances nothing creates /var/lib/headscales.
  config = lib.mkIf (config.services.headscales != { }) {
    services.restic.jobs = {
      tjoda = mkJob "tjoda";
      # Through tsrestic on storage.ldn, which refuses to delete. No prune until
      # the rest-server on the same files is off: it knows no hold.
      ldn = mkJob "ldn" // {
        repository = "rest:http://tsrestic-ldn.dalby.ts.net/ldn/headscale.giga.fap.no/";
        pruneOpts = [ ];
      };
      # Through tsrestic on storage.giga, which refuses to delete: it prunes by its
      # own rules when this host asks. Opaque repo name: nothing host-identifying
      # at the provider.
      jotta = mkJob "jotta" // {
        repository = "rest:http://restic-giga.dalby.ts.net/jotta/65cbc9395de1f7abf63f68ad38a1e99e/";
        pruneOpts = [ ];
        serverPrune = true;
        # Jotta egress is paid/slow: metadata only, monthly.
        check = {
          args = [ ];
          interval = "monthly";
        };
      };
    };

    # A backup of the bare mountpoint would look like a success.
    systemd.services =
      lib.genAttrs
        (map (site: "restic-backups-${site}") [
          "tjoda"
          "ldn"
          "jotta"
        ])
        (_: {
          unitConfig.RequiresMountsFor = [ "/var/lib/headscales" ];
        });
  };
}

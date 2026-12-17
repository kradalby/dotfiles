{ lib, ... }:
let
  secret = "restic-headscale-giga-token";

  mkJob = site: {
    enable = true;
    inherit site secret;
    paths = [ "/var/lib/headscales" ];
    # Litestream is the database backup. A hot copy of a live sqlite file is
    # not consistent, and restoring one over a good database is a trap.
    extraConfig.exclude = [
      "/var/lib/headscales/*/db.sqlite"
      "/var/lib/headscales/*/db.sqlite-*"
      "/var/lib/headscales/*/.db.sqlite-litestream"
    ];
  };
in
{
  # Inert until the owner creates the repository password (README.md).
  services.restic.jobs = lib.mkIf (builtins.pathExists (../../secrets + "/${secret}.age")) {
    tjoda = mkJob "tjoda";
    ldn = mkJob "ldn";
    # Opaque repo name on Jotta: nothing host-identifying at the provider.
    jotta = mkJob "jotta" // {
      targetHost = "65cbc9395de1f7abf63f68ad38a1e99e";
      # Jotta egress is paid/slow: metadata only, monthly.
      check = {
        args = [ ];
        interval = "monthly";
      };
    };
  };
}

{ lib, pkgs, ... }:
let
  # Decrypted mail: this directory is root-only.
  directory = "/var/lib/vandelay";
  archive = "${directory}/proton.sqlite";
  copy = "${directory}/backup/proton.sqlite";

  sites = [
    "tjoda"
    "ldn"
    "jotta"
  ];

  mkJob = site: minute: {
    enable = true;
    inherit site;
    secret = "restic-proton-ldn-token";
    paths = [
      directory
      # Named too, so a missing copy fails the backup.
      copy
    ];
    # The live file can be mid-write.
    extraConfig.exclude = [
      archive
      "${archive}-*"
      "${copy}.new*"
    ];
    # `restic-<site> tag --add final <id>` keeps the proven last archive for
    # good, whatever happens to the file later.
    pruneOpts = [
      "--keep-tag final"
      "--keep-hourly 24"
      "--keep-daily 90"
      "--keep-monthly 12"
      "--keep-yearly 75"
    ];
    # Not all at once: this guest has too little memory for three restics.
    timerConfig.OnCalendar = "*:${minute}";
  };
in
{
  # Not services.sqlite-backup: its xz -9 needs more memory than this guest has.
  systemd.services = {
    vandelay-copy = {
      description = "consistent copy of the mail archive";
      path = [
        pkgs.findutils
        pkgs.sqlite
      ];
      serviceConfig = {
        Type = "oneshot";
        UMask = "0077";
      };
      script = ''
        test -s ${archive}
        mkdir -p ${dirOf copy}
        # A reader can leave an empty -wal behind; only a filled one is news.
        if [ -e ${copy} ] && [ -z "$(find ${archive} ${archive}-wal -size +0 -newer ${copy} 2>/dev/null)" ]; then
          exit 0
        fi
        rm -f ${copy}.new*
        # Dated before the read, so a write during it makes the next run copy again.
        touch ${copy}.new-start
        sqlite3 -batch -init /dev/null -readonly ${archive} "VACUUM INTO '${copy}.new';"
        test "$(sqlite3 -batch -init /dev/null -readonly ${copy}.new 'PRAGMA integrity_check;')" = ok
        touch -r ${copy}.new-start ${copy}.new
        mv ${copy}.new ${copy}
        rm ${copy}.new-start
      '';
    };
  }
  // lib.genAttrs (map (site: "restic-backups-${site}") sites) (_: {
    requires = [ "vandelay-copy.service" ];
    after = [ "vandelay-copy.service" ];
  });

  services.restic.jobs = {
    tjoda = mkJob "tjoda" "05";
    ldn = mkJob "ldn" "25";
    # Opaque repo name on Jotta: nothing host-identifying at the provider.
    jotta = mkJob "jotta" "45" // {
      targetHost = "0a34993f7d8bc0ca467f779ff7889903";
      # Jotta egress is paid/slow: metadata only, monthly.
      check = {
        args = [ ];
        interval = "monthly";
      };
    };
  };
}

# Mail in and out of mail.giga, over the internet. Here because this host is at
# another provider and may connect to port 25. What it proves, and its setup:
# ../mail.giga/README.md, Round-trip probe.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  secret = ../../secrets/mail-roundtrip.age;
  textfiles = "/var/lib/prometheus-node-exporter-textfile";
in
# Without the secret nothing runs, and MailRoundTripStale fires on the missing metric.
lib.mkIf (builtins.pathExists secret) {
  age.secrets.mail-roundtrip.file = secret;

  systemd.services.mail-roundtrip = {
    description = "Send mail through mail.giga and read it back";
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    environment = {
      PROBE_SMTP = "mail.kradalby.no";
      PROBE_IMAP = "mail.kradalby.no";
      HELO = config.networking.fqdn;
      TEXTFILE_DIR = textfiles;
    };
    serviceConfig = {
      Type = "oneshot";
      EnvironmentFile = config.age.secrets.mail-roundtrip.path;
      ExecStart = "${lib.getExe pkgs.python3} ${./mail-roundtrip.py}";
      TimeoutStartSec = "45min";
      ProtectSystem = "strict";
      ReadWritePaths = [ textfiles ];
      ProtectHome = true;
      PrivateTmp = true;
      NoNewPrivileges = true;
    };
  };

  systemd.timers.mail-roundtrip = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "5min";
      OnUnitActiveSec = "30min";
    };
  };
}

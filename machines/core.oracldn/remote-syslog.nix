# Syslog receiver for hosts that can lose the disk their own logs are on. See
# ../core.ldn/README.md for the senders.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  hosts = import ../../metadata/remote-syslog.nix;
  dir = "/var/log/remote";
  textfileDir = "/var/lib/prometheus-node-exporter-textfile";
in
{
  # A dying host logs its last words as plain datagrams, so UDP: no connection
  # to set up, and no sender that blocks.
  services.rsyslogd = {
    enable = true;
    defaultConfig = "";
    # rawmsg keeps the sender's own timestamp, such as the kernel's.
    extraConfig = ''
      module(load="imudp")
      template(name="remoteFile" type="string" string="${dir}/%fromhost-ip%.log")
      template(name="remoteLine" type="string" string="%timegenerated:::date-rfc3339% %rawmsg:::drop-last-lf%\n")
      ruleset(name="remote") {
        action(type="omfile" dynaFile="remoteFile" template="remoteLine" fileCreateMode="0640")
      }
      input(type="imudp" port="514" ruleset="remote")
    '';
  };
  # The module copies this host's own journal to rsyslog, which has no use for it.
  services.journald.settings.Journal.ForwardToSyslog = false;

  systemd.tmpfiles.rules = [ "d ${dir} 0750 root root -" ];

  networking.firewall.interfaces.tailscale0.allowedUDPPorts = [ 514 ];

  # logrotate runs hourly here; a host in trouble can send a lot in that time.
  services.logrotate.enable = true;
  services.logrotate.settings."${dir}/*.log" = {
    frequency = "daily";
    maxsize = "200M";
    rotate = 30;
    compress = true;
    delaycompress = true;
    missingok = true;
    sharedscripts = true;
    postrotate = "systemctl kill --signal=HUP syslog.service";
  };

  # Nothing is written for a host that never sent: its alert starts with it.
  systemd.services.remote-syslog-exporter = {
    description = "Write the age of each remote host's log to the node_exporter textfile collector";
    startAt = "*:0/5";
    serviceConfig.Type = "oneshot";
    script = ''
      set -eu
      tmp=$(mktemp ${textfileDir}/remote-syslog.prom.XXXXXX)
      trap 'rm -f "$tmp"' EXIT
      {
        echo '# HELP remote_syslog_last_message_timestamp_seconds When the newest log line of a remote host arrived.'
        echo '# TYPE remote_syslog_last_message_timestamp_seconds gauge'
      } >"$tmp"
      ${lib.concatStrings (
        lib.mapAttrsToList (host: ip: ''
          # Rotation moves the log away until the next line arrives.
          newest=$(find ${dir} -name '${ip}.log*' -printf '%Ts\n' | sort -n | tail -1)
          if [ -n "$newest" ]; then
            echo 'remote_syslog_last_message_timestamp_seconds{source="${host}"}' "$newest" >>"$tmp"
          fi
        '') hosts
      )}
      chmod 0644 "$tmp"
      mv -f "$tmp" ${textfileDir}/remote-syslog.prom
    '';
  };
}

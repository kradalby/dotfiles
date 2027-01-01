# core.oracldn's syslog receiver with the two kinds of sender it has to take:
# systemd-netlogd, which IncusOS runs, and raw kernel records from /dev/kmsg.
{ pkgs }:
let
  hosts = import ../metadata/remote-syslog.nix;
in
pkgs.testers.runNixOSTest {
  name = "remote-syslog";

  nodes.receiver = {
    imports = [
      ../common/node-exporter.nix
      ../machines/core.oracldn/remote-syslog.nix
    ];
    networking.firewall.interfaces.eth1.allowedUDPPorts = [ 514 ];
    networking.interfaces.eth1.ipv4.routes = [
      {
        address = hosts.core-ldn;
        prefixLength = 32;
      }
    ];
  };

  nodes.sender =
    { nodes, ... }:
    let
      receiver = nodes.receiver.networking.primaryIPAddress;
    in
    {
      networking.useNetworkd = true;
      # Sends from the address the receiver knows as core-ldn.
      systemd.network.networks."40-eth1" = {
        address = [ "${hosts.core-ldn}/32" ];
        routes = [
          {
            Destination = "${receiver}/32";
            PreferredSource = hosts.core-ldn;
          }
        ];
      };
      # netlogd switches to this user and keeps only the primary group.
      users.users.systemd-journal-netlog = {
        isSystemUser = true;
        group = "systemd-journal";
      };
      systemd.services.netlogd.serviceConfig = {
        ExecStart = "${pkgs.systemd-netlogd}/bin/systemd-netlogd";
        StateDirectory = "systemd/journal-netlogd";
        # What IncusOS writes from its syslog settings. nixpkgs' build reads its
        # own store path, not /etc.
        BindReadOnlyPaths = "${pkgs.writeText "netlogd.conf" ''
          [Network]
          Address=${receiver}:514
          Protocol=udp
          LogFormat=rfc5424
        ''}:${pkgs.systemd-netlogd}/etc/systemd/netlogd.conf";
      };
      systemd.services.kmsg.serviceConfig.ExecStart =
        "${pkgs.socat}/bin/socat -u OPEN:/dev/kmsg UDP-SENDTO:${receiver}:514";
    };

  testScript = ''
    logfile = "/var/log/remote/${hosts.core-ldn}.log"
    start_all()
    receiver.wait_for_unit("syslog.service")
    sender.wait_for_unit("multi-user.target")

    # A host that never sent has no metric, so no alert.
    receiver.succeed("systemctl start remote-syslog-exporter")
    receiver.fail("grep '^remote_syslog' /var/lib/prometheus-node-exporter-textfile/remote-syslog.prom")

    with subtest("journal through netlogd"):
        sender.succeed("systemctl start netlogd", "logger from-the-journal")
        receiver.wait_until_succeeds(f"grep -q from-the-journal {logfile}", timeout=30)
        sender.succeed("systemctl stop netlogd")

    with subtest("kernel records"):
        sender.succeed("systemctl start kmsg", "echo from-the-kernel >/dev/kmsg")
        receiver.wait_until_succeeds(f"grep -Eq '[0-9]+,[0-9]+,[0-9]+,-;from-the-kernel' {logfile}", timeout=30)

    with subtest("rotation keeps receiving and keeps the metric"):
        receiver.succeed(f"truncate -s 201M {logfile}", "systemctl start logrotate", f"test -e {logfile}.1")
        receiver.succeed("systemctl start remote-syslog-exporter")
        sender.succeed("echo after-rotation >/dev/kmsg")
        receiver.wait_until_succeeds(f"grep -q after-rotation {logfile}", timeout=30)
        receiver.succeed("""grep '^remote_syslog_last_message_timestamp_seconds{source="core-ldn"} [0-9]' /var/lib/prometheus-node-exporter-textfile/remote-syslog.prom""")
        receiver.fail("grep core-giga /var/lib/prometheus-node-exporter-textfile/remote-syslog.prom")
  '';
}

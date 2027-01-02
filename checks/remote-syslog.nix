# The log path of core.oracldn end to end: systemd-netlogd, which IncusOS runs,
# sends syslog; Alloy and Loki take it; the Grafana MCP reads it back.
{ pkgs, self }:
let
  hosts = import ../metadata/remote-syslog.nix;
  inherit (self.nixosConfigurations.core-oracldn.config.services.grafana.provision.datasources)
    settings
    ;
in
pkgs.testers.runNixOSTest {
  name = "remote-syslog";

  nodes.receiver =
    { config, lib, ... }:
    {
      imports = [
        ../machines/core.oracldn/loki.nix
        ../machines/core.oracldn/grafana-mcp.nix
      ];
      # Stand-ins for agenix and common/tailscale.nix.
      options.age.secrets = lib.mkOption { type = lib.types.attrsOf lib.types.anything; };
      options.services.tailscale.services = lib.mkOption { type = lib.types.anything; };
      config = {
        age.secrets.grafana-mcp-env.path = "${pkgs.writeText "grafana-mcp-env" ''
          GRAFANA_USERNAME=viewer
          GRAFANA_PASSWORD=viewer
        ''}";
        services.grafana = {
          enable = true;
          declarativePlugins = [ pkgs.grafanaPlugins.loki ];
          settings.security.secret_key = "test";
          provision.enable = true;
          provision.datasources.settings.datasources = lib.filter (d: d.name == "Loki") settings.datasources;
        };
        virtualisation.memorySize = 2048;
        virtualisation.cores = 2;
        networking.firewall.interfaces.eth1.allowedUDPPorts = [ 514 ];
        networking.interfaces.eth1.ipv4.routes = [
          {
            address = hosts.core-ldn;
            prefixLength = 32;
          }
        ];
      };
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
      systemd.services.kmsg-syslog = {
        environment.KMSG_SYSLOG_ADDR = "${receiver}:514";
        serviceConfig.ExecStart = pkgs.lib.getExe pkgs.kmsg-syslog;
      };
    };

  testScript = ''
    import json
    import shlex

    GRAFANA = "http://127.0.0.1:3000"

    def wait_for_log(query):
        receiver.wait_until_succeeds(
            "curl -sfG 127.0.0.1:63465/loki/api/v1/query_range --data-urlencode "
            + shlex.quote(f"query={query}") + " | grep -q '\"values\"'", timeout=30)

    start_all()
    receiver.wait_for_unit("alloy.service")
    receiver.wait_until_succeeds("curl -sf 127.0.0.1:63465/ready", timeout=60)
    receiver.wait_until_succeeds("ss -uln | grep -q ':514 '", timeout=30)
    sender.wait_for_unit("multi-user.target")

    with subtest("journal through netlogd"):
        sender.succeed("systemctl start netlogd", "logger -t someapp -p user.err from-the-journal")
        wait_for_log('{host="core-ldn", app="someapp", level="error"} |= "from-the-journal"')
        sender.succeed("systemctl stop netlogd")

    with subtest("kernel records"):
        sender.succeed("systemctl start kmsg-syslog", "echo '<3>from-the-kernel' >/dev/kmsg")
        wait_for_log('{host="core-ldn", app="kernel", level="error"} |~ `\\] from-the-kernel`')

    with subtest("lines are counted per sender"):
        receiver.succeed("""curl -sf 127.0.0.1:63466/metrics | grep -E '^remote_syslog_lines_total\\{.*source="core-ldn"'""")

    with subtest("nothing but the syslog port is open"):
        receiver.fail("ss -Htln | grep -E ':6346[567] ' | grep -v 127.0.0.1")

    with subtest("an agent reads it through the Grafana MCP"):
        receiver.wait_until_succeeds(f"curl -sf {GRAFANA}/api/health", timeout=90)
        receiver.succeed(
            f"curl -sf -u admin:admin -H 'Content-Type: application/json' {GRAFANA}/api/admin/users "
            """-d '{"login":"viewer","password":"viewer"}'""")
        receiver.wait_until_succeeds("curl -sf http://127.0.0.1:63471/healthz", timeout=30)

        call = {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {
            "name": "query_loki_logs",
            "arguments": {"datasourceUid": "loki", "logql": '{host="core-ldn", app="kernel"} |= "from-the-kernel"'}}}
        answer = receiver.succeed(
            "curl -sf http://127.0.0.1:63471/mcp -H 'Content-Type: application/json' "
            f"-H 'Accept: application/json, text/event-stream' -d {shlex.quote(json.dumps(call))}")
        print(answer)
        assert "from-the-kernel" in answer
  '';
}

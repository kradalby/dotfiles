{
  pkgs,
  self,
  ...
}:
# End-to-end alert pipeline against the REAL core.oracldn Alertmanager route:
# one always-firing rule per severity must reach the receiver the *production*
# route assigns it to. The real receivers point at Discord / healthchecks /
# email (secrets + URLs that can't run in a VM), so they are stubbed to a local
# webhook; the route tree — matchers, receiver names, the heartbeat→deadman
# leg — is the real thing. This catches routing/receiver regressions that
# checkConfig=false and the rule unit tests cannot see. Only the timers are
# shortened so the dead-man's re-notify is observable within the test window.
let
  prodAm =
    self.nixosConfigurations.core-oracldn.config.services.prometheus.alertmanager.configuration;
  prodRoute = prodAm.route;
  prodInhibits = prodAm.inhibit_rules;
  prodRules = builtins.fromJSON (
    builtins.head self.nixosConfigurations.core-oracldn.config.services.prometheus.rules
  );
  vanishedRules = builtins.filter (r: (r.alert or "") == "IncusVMVanished") (
    pkgs.lib.concatMap (g: g.rules) prodRules.groups
  );
  fastRoute = prodRoute // {
    group_wait = "1s";
    group_interval = "2s";
    repeat_interval = "5s";
    routes = map (
      r:
      r
      // {
        group_wait = "1s";
        group_interval = "2s";
        repeat_interval = "5s";
      }
    ) prodRoute.routes;
  };
in
pkgs.testers.runNixOSTest {
  name = "monitoring-pipeline";

  nodes.machine = { pkgs, lib, ... }: {
    # Grafana's read-only path to Alertmanager, as production runs it.
    imports = [ ../machines/core.oracldn/alertmanager-read.nix ];
    environment.systemPackages = [ pkgs.curl ];

    # Start Prometheus only after the sinks are ready: otherwise its initial
    # source-alert batch can fail, while later guest alerts arrive first.
    systemd.services.prometheus.wantedBy = lib.mkForce [ ];
    services.prometheus = {
      enable = true;
      globalConfig.evaluation_interval = "2s";

      rules = [
        (builtins.toJSON {
          groups = [
            {
              name = "test";
              # Run the exact production missing-guest expressions with only
              # their hold time shortened. No Incus metrics exist in this VM.
              # As in production (guest 10m, daemon 5m), the source fires
              # before the guests, giving Alertmanager time to inhibit them.
              rules = map (r: r // { for = "10s"; }) vanishedRules ++ [
                {
                  alert = "Watchdog";
                  expr = "vector(1)";
                  labels.severity = "heartbeat";
                }
                {
                  alert = "AlwaysCritical";
                  expr = "vector(1)";
                  labels.severity = "critical";
                }
                {
                  alert = "AlwaysWarning";
                  expr = "vector(1)";
                  labels.severity = "warning";
                }
                # Inhibition trio: NodeExporterDown{target=X} must suppress a
                # dependent alert sharing target=X, but NOT one with target=Y.
                {
                  alert = "NodeExporterDown";
                  expr = "vector(1)";
                  labels = {
                    severity = "critical";
                    target = "inhibit-test-host";
                  };
                }
                {
                  alert = "DependentAlert";
                  expr = "vector(1)";
                  labels = {
                    severity = "critical";
                    target = "inhibit-test-host";
                  };
                }
                {
                  alert = "IndependentAlert";
                  expr = "vector(1)";
                  labels = {
                    severity = "critical";
                    target = "other-test-host";
                  };
                }
                {
                  alert = "IncusDaemonDown";
                  expr = "vector(1)";
                  labels = {
                    severity = "critical";
                    job = "incus";
                    instance = "core-ldn:8443";
                    host = "core-ldn";
                    target = "core-ldn";
                    hypervisor = "core-ldn";
                  };
                }
                # The same failed scrape also fires ExporterDown; neither may
                # silence the other, or a hypervisor outage pages nobody.
                {
                  alert = "ExporterDown";
                  expr = "vector(1)";
                  labels = {
                    severity = "warning";
                    job = "incus";
                    instance = "core-ldn:8443";
                    host = "core-ldn";
                    target = "core-ldn";
                    hypervisor = "core-ldn";
                  };
                }
                {
                  alert = "AlertmanagerDeliveryErrorBudgetBurn";
                  expr = "vector(1)";
                  labels = {
                    severity = "critical";
                    integration = "discord";
                  };
                }
                {
                  alert = "AlertmanagerDeliveryErrorBudgetBurn";
                  expr = "vector(1)";
                  labels = {
                    severity = "warning";
                    integration = "discord";
                  };
                }
                {
                  alert = "AlertmanagerDeliveryErrorBudgetBurn";
                  expr = "vector(1)";
                  labels = {
                    severity = "warning";
                    integration = "email";
                  };
                }
                {
                  alert = "SeverityInhibitionTest";
                  expr = "vector(1)";
                  labels = {
                    severity = "critical";
                    host = "severity-test-host";
                  };
                }
                {
                  alert = "SeverityInhibitionTest";
                  expr = "vector(1)";
                  labels = {
                    severity = "warning";
                    host = "severity-test-host";
                  };
                }
                {
                  alert = "SeverityInhibitionTest";
                  expr = "vector(1)";
                  labels = {
                    severity = "warning";
                    host = "other-severity-host";
                  };
                }
                {
                  alert = "HypervisorLowDisk";
                  expr = "vector(1)";
                  labels = {
                    severity = "critical";
                    host = "disk-test-host";
                    instance = "disk-test-host:8443";
                    job = "incus";
                    device = "/dev/sda2";
                    mountpoint = "/";
                  };
                }
                {
                  alert = "InstanceLowDiskPerc";
                  expr = "vector(1)";
                  labels = {
                    severity = "warning";
                    host = "disk-test-host";
                    instance = "disk-test-host:8443";
                    job = "incus";
                    device = "/dev/sda2";
                    mountpoint = "/";
                  };
                }
                {
                  alert = "InstanceLowDiskPerc";
                  expr = "vector(1)";
                  labels = {
                    severity = "warning";
                    host = "disk-test-host";
                    instance = "disk-test-host:8443";
                    job = "incus";
                    device = "/dev/sdb1";
                    mountpoint = "/var/lib/incus";
                  };
                }
              ];
            }
          ];
        })
      ];

      alertmanagers = [
        {
          scheme = "http";
          static_configs = [ { targets = [ "localhost:9093" ]; } ];
        }
      ];

      alertmanager = {
        enable = true;
        listenAddress = "127.0.0.1";
        configuration = {
          route = fastRoute;
          # The REAL production inhibit rules — so this test also guards that a
          # dead host's dependents are suppressed while independents still fire.
          inhibit_rules = prodInhibits;
          # Stub the three production receivers to a local webhook. Names MUST
          # match what the real route references (discord / critical / deadman)
          # — a rename in the route with no matching receiver fails the test.
          receivers = [
            {
              name = "discord";
              webhook_configs = [ { url = "http://127.0.0.1:8081/discord"; } ];
            }
            {
              name = "critical";
              webhook_configs = [ { url = "http://127.0.0.1:8081/critical"; } ];
            }
            {
              name = "deadman";
              webhook_configs = [
                {
                  url = "http://127.0.0.1:8081/deadman";
                  send_resolved = false;
                }
              ];
            }
          ];
        };
      };
    };

    # Tiny webhook stub recording which receiver delivered.
    systemd.services.webhook-stub = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig.ExecStart = pkgs.writers.writePython3 "webhook-stub" { } ''
        import http.server
        import json


        class H(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
                alerts = json.loads(body)["alerts"]
                with open("/tmp/hits", "a") as f:
                    f.write(json.dumps({"path": self.path, "alerts": alerts}) + "\n")
                self.send_response(200)
                self.end_headers()


        http.server.HTTPServer(("127.0.0.1", 8081), H).serve_forever()
      '';
    };
  };

  testScript = ''
    import json

    machine.wait_for_unit("alertmanager.service")
    machine.wait_for_unit("webhook-stub.service")
    machine.wait_for_open_port(9093)
    machine.wait_for_open_port(8081)
    machine.succeed("systemctl start prometheus.service")
    machine.wait_for_unit("prometheus.service")
    machine.wait_for_open_port(9090)

    # Each severity must land at the receiver the PRODUCTION route assigns:
    # heartbeat→deadman, critical→critical, warning→discord.
    expected = {
        "Watchdog": "/deadman",
        "AlwaysCritical": "/critical",
        "AlwaysWarning": "/discord",
        "NodeExporterDown": "/critical",
        "IndependentAlert": "/critical",
        "IncusDaemonDown": "/critical",
        "IncusVMVanished": "/critical",
    }
    for name in expected:
        machine.wait_until_succeeds(
            f"grep -q '\"alertname\": \"{name}\"' /tmp/hits", timeout=120
        )
    hits = [json.loads(line) for line in machine.succeed("cat /tmp/hits").splitlines()]
    received = {
        (a["labels"]["alertname"], hit["path"])
        for hit in hits
        for a in hit["alerts"]
        if a["labels"]["alertname"] in expected
    }
    # Seeing all three paths alone also passes if critical/warning routes are
    # swapped. Every alert must reach its expected receiver exclusively.
    assert received == set(expected.items()), received

    # The heartbeat route must keep re-notifying (dead-man semantics).
    machine.succeed("cp /tmp/hits /tmp/hits.snapshot")
    machine.wait_until_succeeds(
        "[ $(grep -c /deadman /tmp/hits) -gt $(grep -c /deadman /tmp/hits.snapshot) ]",
        timeout=120,
    )

    # Inhibition: NodeExporterDown{target=inhibit-test-host} must suppress
    # DependentAlert (same target) but NOT IndependentAlert (other target).
    # Wait for the independent + source to arrive (pipeline settled), then
    # assert the dependent was never delivered — the suppression held.
    machine.wait_until_succeeds("grep -q IndependentAlert /tmp/hits", timeout=120)
    machine.succeed("grep -q NodeExporterDown /tmp/hits")
    machine.fail("grep -q DependentAlert /tmp/hits")

    # A missing guest on the failed hypervisor must be inhibited, while the
    # identically named alert for the other hypervisor must still be delivered.
    # Inspect individual alerts inside grouped notifications, not just paths.
    machine.wait_until_succeeds("grep -q garnix /tmp/hits", timeout=120)
    machine.wait_until_succeeds("grep -q '\"name\": \"gw\"' /tmp/hits", timeout=120)
    machine.wait_until_succeeds(
        "grep -q '\"name\": \"headscale\"' /tmp/hits", timeout=120
    )
    machine.wait_until_succeeds("grep -q '\"name\": \"web\"' /tmp/hits", timeout=120)
    # dev exists on both hypervisors: only core-giga's may arrive.
    machine.wait_until_succeeds("grep -q '\"name\": \"dev\"' /tmp/hits", timeout=120)
    machine.wait_until_succeeds(
        "grep -q '\"name\": \"hermes\"' /tmp/hits", timeout=120
    )
    hits = [json.loads(line) for line in machine.succeed("cat /tmp/hits").splitlines()]
    guests = {
        (a["labels"]["name"], a["labels"]["hypervisor"])
        for hit in hits
        for a in hit["alerts"]
        if a["labels"]["alertname"] == "IncusVMVanished"
    }
    assert guests == {
        ("garnix", "gigabuilder"),
        ("gw", "core-giga"),
        ("headscale", "core-giga"),
        ("web", "core-giga"),
        ("dev", "core-giga"),
        ("hermes", "core-giga"),
    }, guests
    daemon = [
        (a["labels"]["alertname"], hit["path"])
        for hit in hits
        for a in hit["alerts"]
        if a["labels"].get("hypervisor") == "core-ldn"
    ]
    assert set(daemon) == {("IncusDaemonDown", "/critical")}, daemon

    # A critical delivery failure must suppress only its integration's warning.
    # These alerts deliberately lack host, matching the generated Sloth labels.
    machine.wait_until_succeeds('grep -q "email" /tmp/hits', timeout=120)
    machine.wait_until_succeeds('grep -q "other-severity-host" /tmp/hits', timeout=120)
    hits = [json.loads(line) for line in machine.succeed("cat /tmp/hits").splitlines()]
    delivery = {
        (a["labels"]["integration"], a["labels"]["severity"], hit["path"])
        for hit in hits
        for a in hit["alerts"]
        if a["labels"]["alertname"] == "AlertmanagerDeliveryErrorBudgetBurn"
    }
    assert delivery == {
        ("discord", "critical", "/critical"),
        ("email", "warning", "/discord"),
    }, delivery

    # Without integration on either alert, same-host severity inhibition still
    # applies, while the warning from another host must be delivered.
    severity = {
        (a["labels"]["host"], a["labels"]["severity"], hit["path"])
        for hit in hits
        for a in hit["alerts"]
        if a["labels"]["alertname"] == "SeverityInhibitionTest"
    }
    assert severity == {
        ("severity-test-host", "critical", "/critical"),
        ("other-severity-host", "warning", "/discord"),
    }, severity

    # A critically low root inhibits its own percentage warning, not the
    # warning for another filesystem on the same host.
    machine.wait_until_succeeds("grep -q /var/lib/incus /tmp/hits", timeout=120)
    hits = [json.loads(line) for line in machine.succeed("cat /tmp/hits").splitlines()]
    disks = {
        (a["labels"]["alertname"], a["labels"]["mountpoint"], hit["path"])
        for hit in hits
        for a in hit["alerts"]
        if a["labels"].get("host") == "disk-test-host"
    }
    assert disks == {
        ("HypervisorLowDisk", "/", "/critical"),
        ("InstanceLowDiskPerc", "/var/lib/incus", "/discord"),
    }, disks

    # Grafana reads alerts through the read-only listener: the Fleet panel's
    # exact GET answers, every write is refused before Alertmanager sees it.
    ro = "http://127.0.0.1:63485"
    machine.wait_for_open_port(63485)
    panel = json.loads(machine.succeed(
        f"curl -sf '{ro}/api/v2/alerts?active=true&silenced=false&inhibited=false"
        "&filter=severity%3D~%22critical%7Cwarning%22'"
    ))
    names = {a["labels"]["alertname"] for a in panel}
    assert "AlwaysCritical" in names and "Watchdog" not in names, names
    assert "DependentAlert" not in names, names

    silence = json.dumps({
        "matchers": [{"name": "alertname", "value": "AlwaysCritical", "isRegex": False}],
        "startsAt": "2000-01-01T00:00:00Z",
        "endsAt": "2100-01-01T00:00:00Z",
        "createdBy": "test",
        "comment": "test",
    })
    alert = json.dumps([{"labels": {"alertname": "Injected", "severity": "critical"}}])

    # --path-as-is sends dot segments as written; curl would collapse them.
    def status(method, base, path, body="", header=""):
        request = "--head" if method == "HEAD" else f"-X {method}"
        data = f"--data-raw '{body}'" if body else ""
        return machine.succeed(
            f"curl -s --path-as-is -o /dev/null -w '%{{http_code}}' {request} "
            f"-H 'Content-Type: application/json' {header} {data} '{base}{path}'"
        ).strip()

    for method, path, body, header, want in [
        ("POST", "/api/v2/silences", silence, "", "404"),
        ("POST", "/api/v2/alerts", alert, "", "403"),
        ("PUT", "/api/v2/alerts", alert, "", "403"),
        ("DELETE", "/api/v2/silence/x", "", "", "404"),
        ("GET", "/api/v2/silences", "", "", "404"),
        ("GET", "/api/v2/status", "", "", "404"),
        ("GET", "/api/v2/alerts/groups", "", "", "404"),
        ("GET", "/api/v2/alerts/", "", "", "404"),
        ("GET", "/api/v2/alerts/../silences", "", "", "404"),
        ("GET", "/api/v2/alerts/%2e%2e/silences", "", "", "404"),
        ("GET", "/api/v2/alerts/%2E%2E/silences", "", "", "404"),
        ("GET", "/api/v2/silences/../alerts", "", "", "200"),
        ("POST", "/api/v2/silences/../alerts", alert, "", "403"),
        # nginx admits HEAD with GET; Alertmanager's API answers it 405.
        ("HEAD", "/api/v2/alerts", "", "", "405"),
        # Alertmanager's API ignores method overrides; a GET stays a read.
        ("GET", "/api/v2/alerts", alert, "-H 'X-HTTP-Method-Override: POST'", "200"),
    ]:
        got = status(method, ro, path, body, header)
        assert got == want, (method, path, header, got)
    am = "http://127.0.0.1:9093"
    assert machine.succeed(f"curl -sf {am}/api/v2/silences").strip() == "[]"
    alerts = json.loads(machine.succeed(f"curl -sf {am}/api/v2/alerts"))
    assert "Injected" not in {a["labels"]["alertname"] for a in alerts}, alerts

    # The same bodies are writes Alertmanager accepts, so the refusals above
    # come from the listener, not from malformed requests.
    assert status("POST", am, "/api/v2/silences", silence) == "200"
    assert status("POST", am, "/api/v2/alerts", alert) == "200"
  '';
}

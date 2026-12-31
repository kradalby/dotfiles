{
  inputs,
  pkgs,
  config,
  lib,
  ...
}:
let
  # Dot-free flake keys match tailnet names and select each host once.
  allHosts = lib.filter (host: !(lib.hasInfix "." host)) (
    lib.attrNames inputs.self.nixosConfigurations
  );

  # tailscaled serves metrics through its web client on 5252.
  webclientHosts = lib.filter (
    host:
    !(lib.elem "--webclient=false"
      inputs.self.nixosConfigurations.${host}.config.services.tailscale.extraSetFlags
    )
  ) allHosts;

  rexHosts = lib.concatStringsSep "|" (
    lib.filter (
      host: inputs.self.nixosConfigurations.${host}.config.services.rex.loginServer.enable
    ) allHosts
  );

  # Hosts on profiles/dev, which is the only importer of the Codex service.
  devHostList = lib.filter (
    host: inputs.self.nixosConfigurations.${host}.config.systemd.services ? codex-remote-control
  ) allHosts;
  devHosts = lib.concatStringsSep "|" devHostList;
  # A dev host advertises its syncthing VIP only while syncthing runs.
  syncthingDevHosts = lib.filter (
    host:
    inputs.self.nixosConfigurations.${host}.config.services.tailscale.services ? "syncthing-${host}"
  ) devHostList;

  scratchHosts = lib.concatStringsSep "|" (
    lib.filter (
      host: inputs.self.nixosConfigurations.${host}.config.systemd.services ? dev-scratch
    ) allHosts
  );

  setecHosts = lib.concatStringsSep "|" (
    lib.filter (
      host: inputs.self.nixosConfigurations.${host}.config.services.setec-secrets != { }
    ) allHosts
  );

  sdCardWriteRules = lib.concatMap (
    host:
    let
      device = inputs.self.nixosConfigurations.${host}.config.monitoring.sdCardDevice or null;
    in
    lib.optional (device != null) {
      alert = "SDCardSustainedWrites";
      expr = ''increase(node_disk_written_bytes_total{job="nodes",host=${builtins.toJSON host},device=${builtins.toJSON device}}[15m]) > 1024 * 1024'';
      for = "2h";
      labels.severity = "warning";
      annotations = {
        summary = "Sustained SD card writes on {{ $labels.host }}";
        description = "Writes exceeded 1 MiB per 15 minutes for two hours. Check active writers with sudo iotop -oPa.";
      };
    }
  ) allHosts;

  # Hosts with ZFS pools (have zfs_exporter enabled)
  zfsHosts = [
    # "core-terra"
    "core-tjoda"
    "storage-ldn"
    "storage-bassan"
    "gigabuilder"
    "dev-giga"
    "headscale-giga"
    "web-giga"
    "mail-giga"
    "ts1p-giga"
    "storage-giga"
    "mcp-giga"
  ];

  # SMART-monitored disks per host — the same source the exporters read, so the
  # expected disk count below tracks the device list automatically.
  smartctlDisks = import ../../metadata/smartctl.nix;
  smartctlHosts = lib.attrNames smartctlDisks;

  # Pushgateway metrics persist while laptops are offline. Expect a timestamp
  # from every laptop with configured backups, even when its peer still pushes.
  rusticHosts = map (host: host.config.networking.hostName) (
    lib.attrValues (
      lib.filterAttrs (
        _: host: (host.config.services.rustic.backups or { }) != { }
      ) inputs.self.darwinConfigurations
    )
  );

  # One SmartctlDiskMissing rule per host, expected count derived from the disk
  # list. A disk vanishing from the exporter (dead disk/controller, or a stale
  # list) drops the count below the expected N and pages; a fully-down exporter
  # is caught by ExporterDown instead, so this stays quiet during a planned
  # outage (e.g. storage-bassan mid-move) rather than false-paging critical.
  smartctlMissingRules = lib.mapAttrsToList (host: disks: {
    alert = "SmartctlDiskMissing";
    # `count` over an empty vector yields no series (not 0), so `< N` alone
    # goes silent when EVERY series vanishes while the exporter still answers
    # (metric rename, device-enumeration break). The `unless` clause covers
    # that: exporter up but zero SMART series → fire (ZFSPoolMissing pattern).
    expr = ''count by (host) (smartctl_device_smart_status{host="${host}"}) < ${toString (lib.length disks)} or (up{job="smartctl",host="${host}"} == 1 unless on (host) smartctl_device_smart_status{host="${host}"})'';
    for = "15m";
    labels.severity = "critical";
    annotations = {
      summary = "${host}: fewer than ${toString (lib.length disks)} disks report SMART";
      description = "A monitored disk (or the whole metric) disappeared from the smartctl exporter on ${host} — dead disk, dead controller, renamed metric, or metadata/smartctl.nix is stale.";
    };
  }) smartctlDisks;

  # Hosts with smokeping exporter
  smokepingHosts = [
    # "core-terra"
    "core-tjoda"
  ];

  # Hosts running Nginx with nginxlog exporter (port 9117)
  nginxlogHosts = [
    "core-oracldn"
    # "core-terra"
    "gigabuilder"
    "gw-giga"
  ];

  # Restic REST server Tailscale service names
  resticHosts = [
    "restic-tjoda"
    "restic-ldn"
    # "restic-terra"
  ];

  gwNet = lib.importJSON ../gw.giga/network.json;
  gwAddress = cidr: lib.head (lib.splitString "/" cidr);

  blackboxConfigFile = pkgs.writeText "blackbox.conf" ''
    modules:
      http_prometheus:
        prober: http
        timeout: 5s
        http:
          method: GET
          preferred_ip_protocol: "ip4"
          ip_protocol_fallback: false
          valid_http_versions: ["HTTP/1.1", "HTTP/2"]
          valid_status_codes: [200, 301, 302]
          enable_http2: false
          fail_if_ssl: false
          fail_if_not_ssl: true
          tls_config:
            insecure_skip_verify: false
      http_prometheus_v6:
        prober: http
        timeout: 5s
        http:
          preferred_ip_protocol: "ip6"
          ip_protocol_fallback: false
          fail_if_not_ssl: true
      icmp:
        prober: icmp
        timeout: 10s
        icmp:
          preferred_ip_protocol: ip4
      http_greader:
        prober: http
        http:
          valid_status_codes: [200]
          headers:
            Authorization: "GoogleLogin auth=test/1"
          fail_if_body_not_matches_regexp: ["^PASS$"]
      # Tailnet-only services: tsnet/Serve certs, and 401/403 count as alive
      # (auth-gated endpoints like garnix /api/whoami).
      http_tailnet:
        prober: http
        timeout: 5s
        http:
          method: GET
          preferred_ip_protocol: "ip4"
          ip_protocol_fallback: false
          valid_status_codes: [200, 301, 302, 401, 403]
          fail_if_ssl: false
          fail_if_not_ssl: false
      # Inference APIs are unauthenticated inside the tailnet. A 403 means the
      # Serve Host header was rejected, so it must fail this probe.
      http_inference:
        prober: http
        timeout: 5s
        http:
          method: GET
          preferred_ip_protocol: "ip4"
          ip_protocol_fallback: false
          valid_status_codes: [200]
      tcp_connect:
        prober: tcp
        timeout: 5s
        tcp:
          preferred_ip_protocol: ip4
      # The mail modules check the certificate against the name in the target.
      smtp_starttls:
        prober: tcp
        timeout: 5s
        tcp:
          preferred_ip_protocol: ip4
          query_response:
            - expect: "^220 .*SMTP"
            - send: "EHLO ${config.networking.fqdn}"
            - expect: "^250[ -]STARTTLS"
            - send: "STARTTLS"
            - expect: "^220 "
            - starttls: true
            - send: "EHLO ${config.networking.fqdn}"
            - expect: "^250 "
            - send: "QUIT"
            - expect: "^221 "
      smtps:
        prober: tcp
        timeout: 5s
        tcp:
          preferred_ip_protocol: ip4
          tls: true
          query_response:
            - expect: "^220 .*SMTP"
            - send: "QUIT"
            - expect: "^221 "
      imaps:
        prober: tcp
        timeout: 5s
        tcp:
          preferred_ip_protocol: ip4
          tls: true
          query_response:
            - expect: "^[*] OK"
            - send: "a LOGOUT"
            - expect: "^a OK"
  '';

  # Filesystem filter for disk alerts — excludes virtual, boot, and Incus
  # filesystems. Incus guests have dedicated alerts (role="incus"), but the
  # Incus *host* carries no role label, so two host-side mounts leak through and
  # storm on every build spike: /var/lib/lxcfs (fuse.lxcfs always reports 0 free)
  # and the per-VM /var/lib/incus/devices/*.mount config datasets (~500MB ZFS
  # metadata, not the real VM disk). Exclude both by fstype and mountpoint.
  diskFilter = ''fstype!~"(tmpfs|ramfs|fuse.lxcfs)",mountpoint!~"^/boot.?/?.*",mountpoint!~"^/var/lib/incus/devices/.*",role!="incus"'';

  # Every job carries a port-free "host" label so Alertmanager can group and
  # inhibit per machine; the instance label includes the port, which made the
  # inhibit rules' equal=["instance"] never match across exporters.
  hostRelabel = {
    source_labels = [ "__address__" ];
    regex = "([^:]+):?.*";
    target_label = "host";
  };

  # The normalized dependency label: `target` = the host whose failure this
  # alert reflects. For host-scoped exporter jobs that is the host itself, so
  # derive it the same way as `host`. Cross-host sources (blackbox probes,
  # pushed restic metrics, litestream) set `target` explicitly to their backing
  # host below. Alertmanager inhibit_rules key on `target` to collapse a whole
  # host's cascade into one page; anything without `target` is never matched and
  # still pages (footgun-safe by construction — the source always carries it).
  targetRelabel = {
    source_labels = [ "__address__" ];
    regex = "([^:]+):?.*";
    target_label = "target";
  };

  # Restic success timestamps arrive via pushgateway with a `repo` label
  # (tjoda|ldn|jotta) and no host. Map repo → the backup DESTINATION host so a
  # dead destination inhibits its dependent backups. jotta goes through the
  # rclone proxy on core-tjoda for every host EXCEPT storage-ldn (which uploads
  # to Jottacloud directly — no fleet host, so leave `target` unset ⇒ it pages
  # on its own). Go RE2 has no negative lookahead, so allowlist the proxy users.
  resticTargetRelabels = [
    {
      source_labels = [ "repo" ];
      regex = "tjoda";
      target_label = "target";
      replacement = "core-tjoda";
    }
    {
      source_labels = [ "repo" ];
      regex = "ldn";
      target_label = "target";
      replacement = "storage-ldn";
    }
    {
      source_labels = [
        "repo"
        "instance"
      ];
      # restic `instance` is the full dashed fleet name (core-oracldn, dev-ldn,
      # home-ldn, …) since it switched to fqdnOrHostName. jotta rides the
      # core-tjoda proxy for every host EXCEPT storage-ldn (which uploads to
      # Jottacloud directly → leave unset) and the clients of tsrestic below. A
      # host missing here has jotta alerts that escape the core-tjoda inhibition.
      regex = "jotta;(core-tjoda|storage-bassan|mail-giga)";
      target_label = "target";
      replacement = "core-tjoda";
    }
    {
      source_labels = [
        "repo"
        "instance"
      ];
      # Clients of tsrestic.
      regex = "jotta;(home-ldn|hermes|core-oracldn|dev-.*|gigabuilder|web-giga|headscale-giga)";
      target_label = "target";
      replacement = "storage-giga";
    }
  ];

  # Some scrape jobs target a VIP name (s3-tjoda, restic-tjoda, syncthing-*,
  # go.dalby.ts.net, setec…), so hostRelabel/targetRelabel above derive the VIP
  # name, not the host that backs it. Remap `target` to the backing host so a
  # backing-host outage inhibits the VIP's alerts. Anchored + dot-escaped, so it
  # only fires on these exact VIP names and is a no-op for real hostnames.
  vipBacking = {
    "s3-tjoda" = "core-tjoda";
    "restic-tjoda" = "core-tjoda";
    "restic-ldn" = "storage-ldn";
    "restic-giga" = "storage-giga";
    "tsjit" = "ts1p-giga";
    "syncthing-tjoda" = "core-tjoda";
    "syncthing-ldn" = "storage-ldn";
    "syncthing-bassan" = "storage-bassan";
    "syncthing-dev-oracfurt" = "dev-oracfurt";
    "syncthing-cooklang" = "dev-oracfurt";
    "go.dalby.ts.net" = "core-oracldn";
    "setec-ldn.dalby.ts.net" = "ts1p-ldn";
    "setec-giga.dalby.ts.net" = "ts1p-giga";
    # tsnet apps + loopback services scraped by name, backed by a real host
    "hugin" = "core-tjoda";
    "hvor" = "web-giga";
    "krapage" = "web-giga";
    ${aspargesJob} = "core-oracldn";
    "leidenquiz-beta" = "web-giga";
    "localhost" = "core-oracldn"; # prometheus/alertmanager/grafana/oci-usage on this box
    # github-star-feed binds the freshrss container link's host side
    ${config.containers.freshrss.hostAddress} = "core-oracldn";
    "nefit-homekit" = "home-ldn";
    "tasmota-homekit" = "home-ldn";
    "z2m-homekit" = "home-ldn";
  }
  # profiles/dev gives each dev host its own syncthing VIP.
  // lib.listToAttrs (map (host: lib.nameValuePair "syncthing-${host}" host) syncthingDevHosts)
  // lib.optionalAttrs webAsparges.enable { ${webAsparges.hostname} = "web-giga"; }
  // lib.optionalAttrs gradient.enable { ${gradient.domain} = "gigabuilder"; };
  vipTargetRelabels = lib.mapAttrsToList (vip: host: {
    source_labels = [ "host" ];
    regex = builtins.replaceStrings [ "." ] [ ''\.'' ] vip;
    target_label = "target";
    replacement = host;
  }) vipBacking;

  # Guest VM → hypervisor host. A hypervisor going down takes every guest with
  # it, so stamp guest metrics with `hypervisor`; one IncusDaemonDown then
  # inhibits the whole guest cascade (see inhibit_rules) instead of ~20 pages.
  # Only guests are listed — the hypervisors' own metrics stay unlabelled so
  # their real alerts are never inhibited (the incus job self-tags below).
  hypervisorBacking = {
    "dev-ldn" = "core-ldn";
    "home-ldn" = "core-ldn";
    "storage-ldn" = "core-ldn";
    "ts1p-ldn" = "core-ldn";
    "garnix" = "gigabuilder";
    "gw-giga" = "core-giga";
    "headscale-giga" = "core-giga";
    "web-giga" = "core-giga";
    "dev-giga" = "core-giga";
    "mail-giga" = "core-giga";
    "ts1p-giga" = "core-giga";
    "storage-giga" = "core-giga";
    "mcp-giga" = "core-giga";
  };

  # IncusOS hypervisors. Their /1.0/metrics also carries the host's
  # node_exporter, including the SMART textfile IncusOS writes.
  incusosHosts = [
    "core-ldn"
    "core-giga"
  ];

  # Incus instance names drop the site suffix of the tailnet name.
  incusName = guest: lib.removeSuffix "-giga" (lib.removeSuffix "-ldn" guest);

  # Gradient runs only once its secrets exist, and one of them is the token for
  # this scrape.
  gradient = inputs.self.nixosConfigurations.gigabuilder.config.services.gradient;

  # asparges' scrape job, named after its tsnet node; its alert rules ship
  # from the asparges flake, parameterised by it.
  aspargesJob = config.services.asparges.hostname;
  aspargesRules = import ./asparges-rules.nix { inherit inputs pkgs; };

  # The production node: scrape and alerts follow web.giga's own config.
  webGiga = inputs.self.nixosConfigurations.web-giga.config;
  webAsparges = webGiga.services.asparges;
  # headscale servers, labelled `headscale=<name>` so alerts say which one
  # fired. headscale.giga's come from its own config; its host port is
  # 9090 + id (modules/headscales.nix), DNATed to the container.
  headscaleGigaConfig = inputs.self.nixosConfigurations.headscale-giga.config;
  headscaleGiga = headscaleGigaConfig.services.headscales;
  # Instances on headscale.giga that serve real nodes. Add a name at cutover:
  # until then it is empty by design and must not trip HeadscaleNodestoreEmpty.
  # A name not in headscaleGiga fails evaluation (assertions below).
  headscaleGigaLive = [ ];
  headscaleTargets = [
    {
      name = "kradalby";
      target = "core-oracldn:54910";
      live = true;
    }
  ]
  ++ lib.mapAttrsToList (name: icfg: {
    inherit name;
    target = "headscale-giga:${toString (9090 + icfg.id)}";
    live = lib.elem name headscaleGigaLive;
  }) headscaleGiga;

  # absent() retains equality matchers, but cannot recover scrape relabels.
  # Supply the backing labels explicitly so daemon/host inhibition still
  # works when a guest's series has disappeared.
  incusMissingRules = lib.mapAttrsToList (guest: hypervisor: {
    alert = "IncusVMVanished";
    expr = ''absent(incus_memory_MemTotal_bytes{job="incus",instance="${hypervisor}:8443",host="${hypervisor}",name="${incusName guest}"})'';
    for = "10m";
    labels = {
      severity = "critical";
      name = incusName guest;
      inherit hypervisor;
      target = hypervisor;
    };
    annotations = {
      summary = "Incus VM {{ $labels.name }} has vanished from hypervisor metrics";
      description = "The VM no longer reports from its hypervisor — stopped, deleted, or renamed.";
    };
  }) hypervisorBacking;
  hypervisorRelabels = lib.mapAttrsToList (guest: hv: {
    source_labels = [ "host" ];
    regex = guest;
    target_label = "hypervisor";
    replacement = hv;
  }) hypervisorBacking;

  # The full host/target relabel chain used by every simple exporter job.
  hostTargetRelabels = [
    hostRelabel
    targetRelabel
  ]
  ++ vipTargetRelabels
  ++ hypervisorRelabels;

  # Helper for blackbox probe jobs: probe each target through the local
  # blackbox exporter with the given module.
  probeJob = name: module: targets: {
    job_name = name;
    metrics_path = "/probe";
    params.module = [ module ];
    static_configs = [ { inherit targets; } ];
    relabel_configs = [
      {
        source_labels = [ "__address__" ];
        target_label = "__param_target";
      }
      {
        source_labels = [ "__param_target" ];
        target_label = "instance";
      }
      {
        target_label = "__address__";
        replacement = "127.0.0.1:9115";
      }
    ];
  };

  # Blackbox probe job whose targets are grouped by the backing host, so each
  # probe carries `target = <backing host>`. A backing-host outage then inhibits
  # its VIP/endpoint probes. Groups are { target = "host"; targets = [ … ]; }.
  probeJobT =
    name: module: groups:
    (probeJob name module [ ])
    // {
      static_configs = map (g: {
        inherit (g) targets;
        labels = {
          target = g.target;
        }
        // (g.labels or { });
      }) groups;
    };

  # Helper to create a simple scrape job with /metrics path
  scrapeJob = name: targets: {
    job_name = name;
    metrics_path = "/metrics";
    static_configs = [ { inherit targets; } ];
    relabel_configs = hostTargetRelabels;
  };

  # Helper to create scrape jobs for exporters across multiple hosts
  # Takes a job name, list of hostnames, and port number
  exporterJob = name: hosts: port: {
    job_name = name;
    metrics_path = "/metrics";
    static_configs = [
      {
        targets = map (host: "${host}:${toString port}") hosts;
      }
    ];
    relabel_configs = hostTargetRelabels;
  };
in
{
  imports = [ ../../modules/sqlite-backup/monitoring.nix ];
  assertions = map (name: {
    assertion = headscaleGiga ? ${name};
    message = "monitoring.nix: headscaleGigaLive names ${name}, which headscale.giga does not run; HeadscaleNodestoreEmpty would not cover it.";
  }) headscaleGigaLive;
  # tcp:443 endpoints have no TLS termination — Tailscale VIP bug
  # (tailscale/tailscale#19724, #18381); consumers use http.
  # TODO(kradalby): revert when fixed.
  services.tailscale.services = {
    prom = {
      endpoints = {
        "tcp:80" = "http://localhost:${toString config.services.prometheus.port}";
        "tcp:443" = "http://localhost:${toString config.services.prometheus.port}";
      };
    };
    alertmanager = {
      endpoints = {
        "tcp:80" = "http://localhost:${toString config.services.prometheus.alertmanager.port}";
        "tcp:443" = "http://localhost:${toString config.services.prometheus.alertmanager.port}";
      };
    };
    pushgateway = {
      endpoints = {
        "tcp:80" = "http://${config.services.prometheus.pushgateway.web.listen-address}";
        # Terminate TLS before forwarding the Mac's authenticated reports.
        "tcp:443" = "tls-terminated-tcp://127.0.0.1:19091";
      };
    };
  };

  age.secrets.alertmanager-env = {
    file = ../../secrets/alertmanager-env.age;
    owner = config.systemd.services.prometheus.serviceConfig.User;
  };

  # Until the file exists Stalwart is not scraped (../mail.giga/README.md, Metrics).
  age.secrets.stalwart-metrics = lib.mkIf (builtins.pathExists ../../secrets/stalwart-metrics.age) {
    file = ../../secrets/stalwart-metrics.age;
    owner = config.systemd.services.prometheus.serviceConfig.User;
  };

  age.secrets.gradient-metrics = lib.mkIf gradient.enable {
    file = ../../secrets/gradient-metrics.age;
    owner = config.systemd.services.prometheus.serviceConfig.User;
  };

  services.prometheus = {
    enable = true;

    retentionTime = "365d";
    # Whichever limit hits first wins: without a size cap, a year of TSDB
    # growth would eat this VM's disk before the time limit ever applied.
    extraFlags = [ "--storage.tsdb.retention.size=30GB" ];
    webExternalUrl = "http://prom/";

    globalConfig = {
      external_labels = {
        cluster = "homelab";
        site = "oracldn";
      };
    };

    alertmanagers = [
      {
        scheme = "http";
        path_prefix = "/";
        static_configs = [
          { targets = [ "localhost:${toString config.services.prometheus.alertmanager.port}" ]; }
        ];
      }
    ];

    scrapeConfigs = [
      # Node exporter on all hosts (port 9100)
      (exporterJob "nodes" allHosts 9100)

      # Systemd exporter on all hosts (port 9558)
      # systemd_exporter emits dozens of per-unit families; the alerts consume
      # exactly three. Keep only those (plus scrape meta) — the rest was ~37%
      # of all TSDB series with zero consumers.
      (
        (exporterJob "systemd" allHosts 9558)
        // {
          metric_relabel_configs = [
            {
              source_labels = [ "__name__" ];
              # up/scrape_* are synthetic report-path series appended after
              # metric_relabel_configs run — they survive regardless, so the
              # keep-list is exactly the three consumed families.
              regex = "systemd_unit_state|systemd_service_restart_total|systemd_timer_last_trigger_seconds";
              action = "keep";
            }
          ];
        }
      )

      # ZFS exporter on hosts with ZFS pools (port 9134)
      (exporterJob "zfs" zfsHosts 9134)

      # Smartctl exporter on hosts with disk monitoring (port 9633)
      (exporterJob "smartctl" smartctlHosts 9633)

      # Smokeping exporter (port 9374)
      (exporterJob "smokeping" smokepingHosts 9374)

      # Nginx log exporter (port 9117)
      (exporterJob "nginxlog" nginxlogHosts 9117)

      # MQTT exporter on home-ldn (port 9000)
      (scrapeJob "mqtt" [ "home-ldn:9000" ])

      # Restic REST server metrics (via Tailscale service names)
      {
        job_name = "restic-server";
        metrics_path = "/metrics";
        static_configs = [
          { targets = map (h: "${h}:80") resticHosts; }
        ];
        relabel_configs = hostTargetRelabels;
      }

      # rclone serve restic (Jotta proxy) on core.tjoda: core transfer stats
      # only — no per-repo series like rest-server (rclone#7980). Target-down
      # is covered by the generic up==0 alert; the traffic cross-check and
      # metric-rename canary live in the backup rules below.
      (scrapeJob "rclone-jotta" [ "core-tjoda:56901" ])

      # tsrestic (Jotta, on storage.giga): tsnet node, /metrics on :80.
      (scrapeJob "tsrestic" [ "restic-giga:80" ])

      # tsjit (on ts1p.giga): tsnet node, /metrics on :80.
      (scrapeJob "tsjit" [ "tsjit:80" ])

      # Pushgateway: backup success timestamps, sfiber proxy state, rustic
      # laptops — anything Prometheus has no route into pushes here.
      # honor_labels keeps the pushed instance/job labels intact. Scraped
      # locally; producers push in over the svc:pushgateway VIP (ACL-scoped
      # to tag:monitoring in ~/git/infrastructure).
      {
        job_name = "pushgateway";
        metrics_path = "/metrics";
        honor_labels = true;
        static_configs = [ { targets = [ "localhost:9091" ]; } ];
        # Derive `target` from the pushed restic `repo` label (no host on these).
        metric_relabel_configs = resticTargetRelabels;
      }

      # ICMP ping of every scraped host over the tailnet. Splits "host is
      # dead" from "exporter/firewall is broken" in the node alerts below.
      {
        job_name = "tailnet-ping";
        metrics_path = "/probe";
        params = {
          module = [ "icmp" ];
        };
        static_configs = [ { targets = allHosts; } ];
        relabel_configs = [
          {
            source_labels = [ "__address__" ];
            target_label = "__param_target";
          }
          {
            source_labels = [ "__param_target" ];
            target_label = "instance";
          }
          {
            source_labels = [ "__param_target" ];
            target_label = "host";
          }
          {
            target_label = "__address__";
            replacement = "127.0.0.1:9115";
          }
        ];
      }

      # Incus hypervisor metrics (per-VM instance + host node_exporter)
      # Requires: incus config set core.metrics_authentication false
      {
        job_name = "incus";
        scrape_interval = "30s"; # Incus metric collection is expensive, 8s cache
        metrics_path = "/1.0/metrics";
        scheme = "https";
        tls_config = {
          # Self-signed cert, connection is over Tailscale
          insecure_skip_verify = true;
        };
        static_configs = [
          {
            # IncusOS hosts also pass through host node_* series;
            # gigabuilder (nixpkgs incus) exports incus_* only.
            targets = map (h: "${h}:8443") (incusosHosts ++ [ "gigabuilder" ]);
            labels.role = "incus";
          }
        ];
        # Self-tag hypervisor = host so IncusDaemonDown shares the `hypervisor`
        # label with the guests it backs, letting the inhibit rule match.
        relabel_configs = hostTargetRelabels ++ [
          {
            source_labels = [ "host" ];
            target_label = "hypervisor";
          }
        ];
      }

      # tsnixcache: fleet nix cache AND the only GC on gigabuilder's store.
      # tsnet node; private registry (no go_*/process_* series).
      (scrapeJob "tsnixcache" [ "tsnixcache:80" ])

      # ghdl download-metrics scraper: tsnet node, /metrics on :80.
      (scrapeJob "ghdl" [ "ghdl:80" ])

      # garnixlogs: garnix CI logs as plain text. tsnet node, /metrics on :80.
      (scrapeJob "garnixlogs" [ "garnixlogs:80" ])

      # asparges (aspargesgaarden.no): tsnet node, /metrics on :80.
      (scrapeJob aspargesJob [ "${aspargesJob}:80" ])
      (scrapeJob "leidenquiz-beta" [ "leidenquiz-beta:80" ])

      # Application-specific exporters
      # OCI usage exporter binds localhost on this host, no ACL needed
      (scrapeJob "oci-usage" [ "localhost:63461" ])
      (scrapeJob "energyd" [ "localhost:63463" ])
      (scrapeJob "github-star-feed" [ config.services.github-star-feed.listenAddr ])
      (scrapeJob "litestream" (
        [
          "core-oracldn:54909"
          "dev-oracfurt:54909"
        ]
        ++ lib.optional webGiga.services.litestream.enable "web-giga:54909"
        # Off when headscale.giga runs no instance (its litestream.nix).
        ++ lib.optional headscaleGigaConfig.services.litestream.enable "headscale-giga:54909"
      ))
      (
        (scrapeJob "headscale" [ ])
        // {
          # `live` is a label on the target, not a matcher built from a list,
          # so a typo shows up as an evaluation error, not a regex that
          # quietly matches nothing.
          static_configs = map (t: {
            targets = [ t.target ];
            labels = {
              headscale = t.name;
            }
            // lib.optionalAttrs t.live { live = "true"; };
          }) headscaleTargets;
        }
      )

      # atuin shell-history sync server on dev.oracfurt (native metrics).
      # up{job="atuin"} feeds the generic scrape-success burn-rate SLO.
      (scrapeJob "atuin" [ "dev-oracfurt:8889" ])

      # Monitoring must watch itself; the Watchdog/dead-man covers the rest.
      (scrapeJob "prometheus" [ "localhost:9090" ])
      (scrapeJob "alertmanager" [ "localhost:9093" ])

      # Syncthing native metrics via the GUI tailscale services
      # (insecureAdminAccess, no creds). :81 on dev-oracfurt is the cooklang
      # instance. This scrape is itself the liveness check.
      (scrapeJob "syncthing" (
        [
          "syncthing-dev-oracfurt:80"
          "syncthing-cooklang:80"
          "syncthing-ldn:80"
          "syncthing-tjoda:80"
          "syncthing-bassan:80"
        ]
        ++ map (host: "syncthing-${host}:80") syncthingDevHosts
      ))

      # Garage metrics (litestream's replica target, tjoda only), on the
      # admin API via the s3-tjoda VIP; /metrics is public (no metrics_token).
      {
        job_name = "garage";
        static_configs = [ { targets = [ "s3-tjoda:3903" ]; } ];
        relabel_configs = hostTargetRelabels;
      }

      # PostgreSQL exporter (port 9187)
      (scrapeJob "postgres" (
        [
          "core-oracldn:9187"
          "garnix:9187"
        ]
        ++ lib.optional gradient.enable "gigabuilder:9187"
      ))

      # garnix CI backend: native prometheus text on the ROOT path at :8323
      # (prometheusApp [] — /metrics 404s). Queue gauges are NEGATIVE when
      # idle (free slots) and positive when backlogged.
      {
        job_name = "garnix";
        metrics_path = "/";
        static_configs = [ { targets = [ "garnix:8323" ]; } ];
        relabel_configs = hostTargetRelabels;
      }

      # Postfix queue depth on the fleet's SMTP relays.
      (exporterJob "postfix" [ "gigabuilder" "gw-giga" ] 9154)

      # tailscaled usermetrics via the web client listener, fleet-wide.
      # Requires a tailnet ACL grant for tcp:5252 from this host (out-of-band).
      (exporterJob "tailscaled" webclientHosts 5252)

      # Native app metrics over tailnet names. krapage/hvor/nefit expose only
      # go runtime series — up{} liveness is the honest signal there.
      (scrapeJob "grafana" [ "localhost:3000" ])
      (scrapeJob "grafana-mcp" [ "localhost:63471" ])
      # Through the front on mcp.giga, which opens nothing else (metrics.nix there).
      (scrapeJob "mcphub" [ "mcp-giga:63485" ] // { metrics_path = "/mcphub/metrics"; })
      (scrapeJob "mcp-gate" [ "mcp-giga:63485" ] // { metrics_path = "/mcp-gate/metrics"; })
      (scrapeJob "krapage" [ "krapage:80" ])
      (scrapeJob "hvor" [ "hvor:80" ])
      (scrapeJob "hugin" [ "hugin:80" ])
      (scrapeJob "homekit-bridges" [
        "nefit-homekit:80"
        "tasmota-homekit:80"
        "z2m-homekit:80"
      ])

      # golink: note the leading dot in the path; https with a ts.net cert.
      # Full FQDN target so the ts.net cert validates (the cert is for
      # go.dalby.ts.net; the bare "go" name failed x509 SAN verification).
      {
        job_name = "golink";
        scheme = "https";
        metrics_path = "/.metrics";
        static_configs = [ { targets = [ "go.dalby.ts.net:443" ]; } ];
        relabel_configs = hostTargetRelabels;
      }

      # ts1p (setec) secrets server. Assumes the fork exposes varz.Handler at
      # an un-gated /metrics (only ts1p_* counters, no secret material). Full
      # FQDN target so the ts.net cert validates. Reaching it needs the tcp:443
      # tailnet ACL to setec. Each instance by its own name: svc:setec shows only
      # the primary.
      {
        job_name = "ts1p";
        scheme = "https";
        metrics_path = "/metrics";
        static_configs = [
          {
            targets = [
              "setec-ldn.dalby.ts.net:443"
              "setec-giga.dalby.ts.net:443"
            ];
          }
        ];
        relabel_configs = hostTargetRelabels;
      }

      # Service-level probes: "does it respond at all", one tier per exposure.
      #
      # Tailscale VIP tcp:443 does NOT TLS-terminate — an https probe hits a bare
      # HTTP backend ("http response to https client"). These VIPs are http-only
      # until upstream fixes it:
      #   https://github.com/tailscale/tailscale/issues/19724
      #   https://github.com/tailscale/tailscale/issues/18381
      # TODO(kradalby): revert grafana/cook/pdf/owntone to https
      # once resolved. idp + setec stay https — they are tsnet apps that
      # terminate TLS themselves, not services.tailscale.services passthrough.
      (probeJobT "tailnet-probes" "http_tailnet" (
        [
          {
            target = "core-oracldn";
            labels.__param_module = "http_greader";
            targets = [ "http://freshrss.containers:63468/api/greader.php/check/compatibility" ];
          }
          {
            target = "core-oracldn";
            targets = [
              "http://grafana.dalby.ts.net"
              "http://grafana-mcp.dalby.ts.net/healthz"
              "http://pdf.dalby.ts.net"
              "http://go.dalby.ts.net"
              # energyd, loopback only
              "http://localhost:63463/healthz"
              # 503 until the first upstream poll succeeds
              "http://${config.services.github-star-feed.listenAddr}/feed"
            ];
          }
          {
            target = "mcp-giga";
            targets = [
              # Through the hub's filtering proxy; 503 while the database is unreachable.
              "http://mcp-giga:63485/mcphub/readyz"
              # Over the tailnet, as its clients come in.
              "https://mcp-gate.dalby.ts.net/healthz"
              "http://mcp-giga:63485/picnic/health"
            ];
          }
          {
            target = "dev-oracfurt";
            targets = [
              "https://idp.dalby.ts.net/.well-known/openid-configuration"
              "http://cook.dalby.ts.net"
              "https://cook-mcp.dalby.ts.net/status"
            ];
          }
          {
            # svc:setec, on two hosts. Its own target, so that one site going
            # down does not silence it.
            target = "setec";
            targets = [ "https://setec.dalby.ts.net/healthz" ];
          }
          {
            target = "ts1p-ldn";
            targets = [ "https://setec-ldn.dalby.ts.net/healthz" ];
          }
          {
            target = "ts1p-giga";
            targets = [ "https://setec-giga.dalby.ts.net/healthz" ];
          }
          {
            # 403 is the healthy answer: it knows the caller and refuses.
            target = "ts1p-giga";
            targets = [ "https://tsjit.dalby.ts.net" ];
          }
        ]
        ++ map (host: {
          target = host;
          targets = [ "http://${host}:8846" ]; # ac-web
        }) devHostList
        ++ [
          {
            target = "home-ldn";
            targets = [
              "http://owntone.dalby.ts.net"
            ];
          }
          {
            target = "core-tjoda";
            targets = [ "http://s3-tjoda:3903/health" ];
          }
        ]
        ++ lib.optional gradient.enable {
          target = "gigabuilder";
          targets = [ "${gradient.serveUrl}/api/v1/health" ];
        }
      ))

      # rpi5.ldn parked (flake.nix); restore with it.
      # (probeJobT "inference-probes" "http_inference" [
      #   {
      #     target = "rpi5-ldn";
      #     targets = [ "http://llm-rpi5.dalby.ts.net/api/version" ];
      #   }
      # ])

      # tsrestic's test repository, so through grant, server, Jotta login and
      # Jotta. Only 200 will do: 403 is no grant, 502 and 503 are no Jotta. Its
      # own interval, because each probe asks Jotta.
      (
        (probeJobT "tsrestic-probe" "http_inference" [
          {
            target = "storage-giga";
            targets = [ "http://restic-giga.dalby.ts.net/jotta/probe/config" ];
          }
        ])
        // {
          scrape_interval = "2m";
        }
      )

      (probeJobT "tcp-probes" "tcp_connect" [
        {
          target = "core-tjoda";
          targets = [ "core-tjoda:445" ];
        }
        {
          target = "storage-ldn";
          targets = [ "storage-ldn:445" ];
        }
        {
          # Senders queue when they cannot reach the relay, so its own queue
          # metric stays healthy.
          target = "gw-giga";
          targets = [ "gw-giga:25" ];
        }
      ])

      # The label overrides the job's module.
      (probeJobT "mail-probes" "smtp_starttls" [
        {
          target = "mail-giga";
          targets = [ "mail.kradalby.no:25" ];
        }
        {
          target = "mail-giga";
          targets = [ "mail.kradalby.no:465" ];
          labels.__param_module = "smtps";
        }
        {
          target = "mail-giga";
          targets = [ "mail.kradalby.no:993" ];
          labels.__param_module = "imaps";
        }
      ])

      # Watch the dead-man's own egress path. The Watchdog + litestream
      # heartbeat ping hc-ping.com (the hosted healthchecks.io ping host — a
      # SEPARATE domain from the healthchecks.io dashboard); if THIS box loses
      # its route there (DNS, egress firewall, provider outage) the out-of-band
      # notifier goes blind while we still look healthy. Probing the actual
      # ping host means a broken transport pages via Discord now, instead of
      # surfacing 15m later as a missed ping. Own job (not https-probes) so it
      # stays warning, not a critical page for someone else's downtime.
      (probeJob "deadman-transport" "http_prometheus" [ "https://hc-ping.com" ])

      # Blackbox HTTPS probing for public endpoints
      {
        job_name = "https-probes";
        metrics_path = "/probe";
        params = {
          module = [ "http_prometheus" ];
        };
        static_configs = [
          {
            # all served from core-oracldn (nginx + the apps behind it)
            labels.target = "core-oracldn";
            targets = [
              # /health pings the headscale DB and 500s on failure; probing /
              # only exercised a static 200 handler.
              "https://headscale.kradalby.no/health"
              "https://umami.kradalby.no"
              config.services.asparges.baseURL
            ];
          }
          {
            # garnix CI edge; its documented failure mode (disk full →
            # postgres recovery loop → 500s) fails this probe.
            labels.target = "garnix";
            targets = [ "https://garnix.kradalby.no" ];
          }
          {
            labels.target = "gw-giga";
            targets = [
              "https://fap.no"
              "https://www.fap.no"
              "https://dalby.cc"
              "https://www.dalby.cc"
              "https://klatrerosen.no"
              "https://www.klatrerosen.no"
              "https://kavik.no"
              "https://www.kavik.no"
              "https://gw.giga.fap.no"
              "https://giga.fap.no"
              webAsparges.baseURL
              "https://kradalby.no"
              "https://hvor.kradalby.no?from=discord"
              "https://leidenquiz.kradalby.no"
              "https://files.kradalby.no"
              "https://www.aspargesgaarden.no"
              "https://xn--aspargesgrden-xfb.no"
              "https://www.xn--aspargesgrden-xfb.no"
            ];
          }
          {
            labels.target = "mail-giga";
            targets = [ "https://mail.kradalby.no" ];
          }
          {
            # Not on our hosts, so no `target`: no host outage explains them.
            targets = [
              "https://resume.kradalby.no"
              "https://sandefjordfiber.no"
              "https://minside.sandefjordfiber.no/public/order"
            ];
          }
        ];
        relabel_configs = [
          {
            source_labels = [ "__address__" ];
            target_label = "__param_target";
          }
          {
            source_labels = [ "__param_target" ];
            target_label = "instance";
          }
          {
            target_label = "__address__";
            replacement = "127.0.0.1:9115";
          }
        ];
      }

      # The certificate for gw.giga's bare addresses lives under a week, so
      # the https-probes expiry rules would always fire on it.
      (probeJobT "gw-probes" "http_prometheus" [
        {
          target = "gw-giga";
          targets = [ "https://${gwAddress gwNet.wan.address4}" ];
        }
      ])
      (probeJobT "gw-probes-v6" "http_prometheus_v6" [
        {
          target = "gw-giga";
          # The other sites are CNAMEs to gw; these have AAAA records of their own.
          targets = [
            "https://[${gwAddress gwNet.wan6.address6}]"
            webAsparges.baseURL
            "https://www.aspargesgaarden.no"
            "https://xn--aspargesgrden-xfb.no"
            "https://www.xn--aspargesgrden-xfb.no"
          ];
        }
      ])

      # Blackbox ICMP probing for Tjoda devices
      {
        job_name = "tjoda-ping";
        metrics_path = "/probe";
        params = {
          module = [ "icmp" ];
        };
        static_configs = [
          {
            labels.site = "tjoda";
            targets = [
              # Unifi
              "love-loft-switch.tjoda.fap.no"
              "love-kontor-switch.tjoda.fap.no"
              "love-scene-switch.tjoda.fap.no"
              "hus-kontor-ap.tjoda.fap.no"
              "hus-spisestue-ap.tjoda.fap.no"
              "love-scene-ap.tjoda.fap.no"

              # TODO(kradalby): no successful probe in 7+ days as of 2026-08-11
              # (decommissioned or renamed). Reconcile against the Unifi
              # controller: re-add the live ones, delete the rest.
              # "hus-kontor-printer.tjoda.fap.no"
              # "love-kontor-printer.tjoda.fap.no"
              # "hus-kontor-switch.tjoda.fap.no"
              # "bryggerhus-switch.tjoda.fap.no"
              # "love-selskap-ap.tjoda.fap.no"
              # "love-lager-ap.tjoda.fap.no"
              # "bryggerhus-ap.tjoda.fap.no"
              # "atlas-probe.tjoda.fap.no"
            ];
          }
        ];
        relabel_configs = [
          {
            source_labels = [ "__address__" ];
            target_label = "__param_target";
          }
          {
            source_labels = [ "__param_target" ];
            target_label = "instance";
          }
          {
            target_label = "__address__";
            replacement = "127.0.0.1:9115";
          }
        ];
      }

      # Tasmota smart plugs. 60s: each scrape is a real HTTP round-trip to
      # every plug, cross-WAN from Oracle London — 10s was ~95k probes/day
      # for energy data nothing reads at that resolution.
      {
        job_name = "tasmota";
        metrics_path = "/probe";
        scrape_interval = "60s";
        static_configs = [
          {
            targets = [
              # Fully-qualified: bare .ldn resolves nothing (no producer). The
              # <name>.ldn.fap.no A records are public (terraform, from UniFi
              # fixed IPs) and reachable via dev.ldn's 192.168.156.0/24 route.
              "living-room-corner.ldn.fap.no"
              "living-room-shelf.ldn.fap.no"
              "living-room-drawer.ldn.fap.no"
              "living-room-sofa.ldn.fap.no"
              "office-light.ldn.fap.no"
              "office-air.ldn.fap.no"
              "living-room-tv.ldn.fap.no"
              "office-fridge.ldn.fap.no"
              "office-workstation.ldn.fap.no"
              "office-fan-heater.ldn.fap.no"
              "staircase-servers.ldn.fap.no"
            ];
          }
        ];
        relabel_configs = [
          {
            source_labels = [ "__address__" ];
            target_label = "__param_target";
          }
          {
            source_labels = [ "__param_target" ];
            target_label = "instance";
          }
          {
            target_label = "__address__";
            replacement = "127.0.0.1:63459";
          }
        ];
      }

      # HomeWizard P1 smart meter — same cross-WAN round-trip as tasmota.
      {
        job_name = "homewizard";
        metrics_path = "/probe";
        scrape_interval = "60s";
        static_configs = [
          {
            targets = [ "power-p1-meter.ldn.fap.no" ];
          }
        ];
        relabel_configs = [
          {
            source_labels = [ "__address__" ];
            target_label = "__param_target";
          }
          {
            source_labels = [ "__param_target" ];
            target_label = "instance";
          }
          {
            target_label = "__address__";
            replacement = "127.0.0.1:63460";
          }
        ];
      }
    ]
    ++ lib.optional webAsparges.enable (scrapeJob webAsparges.hostname [ "${webAsparges.hostname}:80" ])
    ++ lib.optional (config.age.secrets ? stalwart-metrics) {
      job_name = "stalwart";
      metrics_path = "/metrics/prometheus";
      scheme = "https";
      # Its certificate has no tailnet host name.
      tls_config.server_name = "mail.kradalby.no";
      basic_auth = {
        username = "prometheus";
        password_file = config.age.secrets.stalwart-metrics.path;
      };
      static_configs = [ { targets = [ "mail-giga:443" ]; } ];
      relabel_configs = hostTargetRelabels;
    }
    ++ lib.optional gradient.enable {
      job_name = "gradient";
      scheme = "https";
      authorization.credentials_file = config.age.secrets.gradient-metrics.path;
      static_configs = [ { targets = [ "${gradient.domain}:443" ]; } ];
      relabel_configs = hostTargetRelabels;
    };

    # Tested in the asparges repo (flake check `alerts`), beside the metrics.
    ruleFiles = [
      (aspargesRules config.services.asparges)
    ]
    ++ lib.optional webAsparges.enable (aspargesRules webAsparges);

    rules = [
      (builtins.toJSON {
        groups = [
          (import ./timemachine-rules.nix)

          # Node/host-level alerts
          {
            name = "node";
            rules = [
              {
                alert = "ExporterDown";
                expr = ''up{job!="nodes"} == 0'';
                for = "5m";
                labels.severity = "warning";
                annotations = {
                  summary = "Exporter {{ $labels.job }} down on {{ $labels.instance }}";
                  description = "The {{ $labels.job }} exporter on {{ $labels.instance }} has been unreachable for more than 5 minutes.";
                };
              }
              {
                alert = "NodeExporterDown";
                # "unless ping ok" (not "and ping failed") so this still fires
                # if the blackbox exporter itself is dead.
                expr = ''up{job="nodes"} == 0 unless on (host) probe_success{job="tailnet-ping"} == 1'';
                for = "5m";
                labels.severity = "critical";
                annotations = {
                  summary = "Host {{ $labels.host }} is unreachable";
                  description = "Node exporter is down and the host does not answer ping over the tailnet. Is it powered on? Is Tailscale running?";
                };
              }
              {
                alert = "HostUpScrapeBroken";
                expr = ''up{job="nodes"} == 0 and on (host) probe_success{job="tailnet-ping"} == 1'';
                for = "5m";
                labels.severity = "warning";
                annotations = {
                  summary = "{{ $labels.host }} answers ping but its node exporter is unreachable";
                  description = "The host is alive but the scrape fails — exporter crashed or a firewall change closed the port (check interfaces.tailscale0.allowedTCPPorts).";
                };
              }
              {
                alert = "NodeTextfileCollectorErrors";
                # A silent 1 here means node_exporter could not read the
                # textfile dir or a .prom in it, so every textfile-backed metric
                # (ZFS snapshot/pool freshness, litestream restore) is dark —
                # the exact gap that hid the sanoid 0600 bug fleet-wide.
                expr = "node_textfile_scrape_error == 1";
                for = "15m";
                labels.severity = "warning";
                annotations = {
                  summary = "{{ $labels.instance }}: node_exporter textfile collector scrape error";
                  description = "node_exporter failed to read the textfile collector directory or a .prom file; textfile-backed metrics (ZFS snapshot/pool, litestream restore) are missing until fixed.";
                };
              }
              {
                alert = "CodexRemoteControlUnavailable";
                expr = ''
                  codex_remote_control_probe_success{host=~"${devHosts}"} == 0
                  or time() - codex_remote_control_probe_timestamp_seconds{host=~"${devHosts}"} > 180
                  or (up{job="nodes",host=~"${devHosts}"} == 1 unless on(host) codex_remote_control_probe_success)
                  or (up{job="nodes",host=~"${devHosts}"} == 1 unless on(host) codex_remote_control_probe_timestamp_seconds)
                '';
                for = "5m";
                labels.severity = "warning";
                annotations = {
                  summary = "Codex remote control is unavailable on {{ $labels.host }}";
                  description = "The Codex app-server probe is disconnected, stale, or missing. Check codex-remote-control.service, its health timer, and the user's Codex login.";
                };
              }
              {
                alert = "SetecSecretsStale";
                expr = ''
                  time() - setec_secrets_last_success_timestamp_seconds{host=~"${setecHosts}"} > 3 * 3600
                  or (up{job="nodes",host=~"${setecHosts}"} == 1 unless on(host) setec_secrets_last_success_timestamp_seconds)
                '';
                for = "15m";
                labels.severity = "warning";
                annotations = {
                  summary = "setec secrets are stale on {{ $labels.host }}";
                  description = "No full fetch from setec for three hours, or none ever. The host runs on its last copies. Check setec-secrets.service, the setec server, and the host's grant in the tailnet policy.";
                };
              }
              {
                alert = "RexLoginServerUnavailable";
                expr = ''
                  rex_login_server_probe_success{host=~"${rexHosts}"} == 0
                  or time() - rex_login_server_probe_timestamp_seconds{host=~"${rexHosts}"} > 180
                  or (up{job="nodes",host=~"${rexHosts}"} == 1 unless on(host) rex_login_server_probe_success)
                  or (up{job="nodes",host=~"${rexHosts}"} == 1 unless on(host) rex_login_server_probe_timestamp_seconds)
                '';
                for = "5m";
                labels.severity = "warning";
                annotations = {
                  summary = "Rex login server is unavailable on {{ $labels.host }}";
                  description = "The Rex login server probe is failing, stale, or missing. Check rex-login-server.service, rex-tailscale-serve.service, and rex-login-server-health.timer.";
                };
              }
              {
                alert = "DevScratchStale";
                expr = ''
                  time() - dev_scratch_timestamp_seconds > 36 * 3600
                  or (up{job="nodes",host=~"${scratchHosts}"} == 1 unless on(host) dev_scratch_timestamp_seconds)
                '';
                for = "30m";
                labels.severity = "warning";
                annotations = {
                  summary = "Daily scratch cleanup is stale on {{ $labels.host }}";
                  description = "Check dev-scratch.service and its timer for a failed or missing run.";
                };
              }
              {
                alert = "DevScratchHigh";
                expr = ''
                  sum by (host) (dev_scratch_bytes)
                    > on(host) 0.1 * node_filesystem_size_bytes{mountpoint="/",job="nodes"}
                  and on(host) (
                    node_filesystem_avail_bytes{mountpoint="/",job="nodes"}
                      < 0.15 * node_filesystem_size_bytes{mountpoint="/",job="nodes"}
                  )
                '';
                for = "30m";
                labels.severity = "warning";
                annotations = {
                  summary = "Scratch uses over 10% of the root disk on {{ $labels.host }}";
                  description = "Less than 15% is available. Inspect dev_scratch_bytes by area and preview tmp-cleanup --scratch-only.";
                };
              }
              {
                alert = "InstanceLowDiskAbs";
                expr = "node_filesystem_avail_bytes{${diskFilter}} / 1024 / 1024 < 1024";
                for = "5m";
                labels.severity = "critical";
                annotations = {
                  summary = "{{ $labels.instance }}: {{ $value }}MB free on {{ $labels.device }} @ {{ $labels.mountpoint }}";
                  description = "Less than 1GB of free disk space left on {{ $labels.mountpoint }}.";
                };
              }
              (
                let
                  low_megabyte = 70;
                in
                {
                  alert = "InstanceLowBootDiskAbs";
                  expr = ''node_filesystem_avail_bytes{mountpoint=~"^/boot.?/?.*"} / 1024 / 1024 < ${toString low_megabyte}'';
                  for = "5m";
                  labels.severity = "critical";
                  annotations = {
                    summary = "{{ $labels.instance }}: {{ $value }}MB free on {{ $labels.device }} @ {{ $labels.mountpoint }}";
                    description = "Less than ${toString low_megabyte}MB of free disk space left on a boot filesystem. A single kernel consumes ~40MB.";
                  };
                }
              )
              {
                alert = "InstanceLowDiskPerc";
                expr = "100 * (node_filesystem_avail_bytes{${diskFilter}} / node_filesystem_size_bytes{${diskFilter}}) < 10";
                for = "5m";
                labels.severity = "warning";
                annotations = {
                  summary = "{{ $labels.instance }}: {{ $value }}% free on {{ $labels.device }}";
                  description = "Less than 10% of free disk space left on {{ $labels.mountpoint }}.";
                };
              }
              {
                alert = "InstanceLowDiskPrediction12Hours";
                expr = "predict_linear(node_filesystem_free_bytes{${diskFilter}}[3h],12 * 3600) < 0";
                for = "2h";
                labels.severity = "warning";
                annotations = {
                  summary = "{{ $labels.instance }}: {{ $labels.mountpoint }} ({{ $labels.device }}) will be full in <12h";
                  description = "Disk {{ $labels.mountpoint }} ({{ $labels.device }}) on {{ $labels.instance }} is predicted to fill within 12 hours based on the last 3 hours of data.";
                };
              }
              {
                alert = "InstanceLowMem";
                expr = ''node_memory_MemAvailable_bytes{job!="incus"} / 1024 / 1024 < node_memory_MemTotal_bytes{job!="incus"} / 1024 / 1024 / 10'';
                for = "30m";
                labels.severity = "critical";
                annotations = {
                  summary = "{{ $labels.instance }}: {{ $value }}% memory available";
                  description = "Less than 10% of memory available for more than 30 minutes.";
                };
              }
              {
                alert = "HighCPULoad";
                expr = ''node_load15 > count without (cpu, mode) (node_cpu_seconds_total{mode="idle"})'';
                for = "15m";
                labels.severity = "warning";
                annotations = {
                  summary = "{{ $labels.instance }}: 15m load average {{ $value }} exceeds CPU count";
                  description = "The 15-minute load average on {{ $labels.instance }} has exceeded the number of CPUs for more than 15 minutes.";
                };
              }
              {
                alert = "OOMKill";
                expr = "increase(node_vmstat_oom_kill[1h]) > 0";
                for = "1m";
                labels.severity = "critical";
                annotations = {
                  summary = "OOM kill detected on {{ $labels.instance }}";
                  description = "A process was killed by the OOM killer on {{ $labels.instance }} in the last hour.";
                };
              }
            ];
          }

          # Systemd service alerts
          {
            name = "systemd";
            rules = [
              {
                alert = "ServiceFailed";
                # Exclude transient scopes (`session-*.scope`, `user@*` slices):
                # an SSH login that exits uncleanly is benign and self-inflicted
                # by the very sessions used to administer the box, but pages
                # critical (Discord + email) here.
                expr = ''systemd_unit_state{state="failed",type!="scope"} > 0'';
                for = "2m";
                labels.severity = "critical";
                annotations = {
                  summary = "{{ $labels.instance }}: service {{ $labels.name }} failed";
                  description = "The systemd unit {{ $labels.name }} on {{ $labels.instance }} has been in failed state for more than 2 minutes.";
                };
              }
              {
                alert = "ServiceFlapping";
                # The old 5m branch was dead code: at a 1m scrape interval a
                # 5m window holds ≤5 samples, so changes() can never exceed 5.
                expr = ''changes(systemd_unit_state{state="failed"}[1h]) > 15'';
                for = "5m";
                labels.severity = "warning";
                annotations = {
                  summary = "{{ $labels.host }}: service {{ $labels.name }} is flapping";
                  description = "The systemd unit {{ $labels.name }} has changed failed-state more than 15 times in the last hour.";
                };
              }
              {
                alert = "ServiceRestartLoop";
                # State sampling at 1m misses fast restart loops entirely;
                # the restart counter does not.
                expr = "increase(systemd_service_restart_total[15m]) > 3";
                for = "5m";
                labels.severity = "warning";
                annotations = {
                  summary = "{{ $labels.host }}: {{ $labels.name }} restarted {{ $value }} times in 15m";
                  description = "The service is crash-looping (Restart=always hides this from failed-state alerts).";
                };
              }
              {
                alert = "SystemdUnitActivatingTooLong";
                # Oneshot backup and check jobs report "activating" for their
                # entire runtime; hourly restic uploads and the weekly repo
                # check (TimeoutStartSec=6h, --retry-lock waits) routinely exceed
                # 5m. They get their own long fuse (or their own timeout) instead
                # of training alert-blindness.
                expr = ''systemd_unit_state{state="activating",name!~"restic-backups-.*\\.service|restic-check-.*\\.service|restic-prune-.*\\.service|postgresqlBackup-.*\\.service|stalwart-restore-test-.*\\.service"} == 1'';
                for = "5m";
                labels.severity = "warning";
                annotations = {
                  summary = "{{ $labels.host }}: unit {{ $labels.name }} stuck activating";
                  description = "The systemd unit {{ $labels.name }} has been in activating state for more than 5 minutes.";
                };
              }
              {
                alert = "BackupJobRunningTooLong";
                # `for` cannot express this: a unit whose run approaches its own
                # timer interval restarts back-to-back, so state="activating"
                # never clears between runs and a `for` clock measures the
                # streak of runs, not any single one. Join the timer's last
                # trigger instead — it advances every invocation, so the age
                # here is always the age of the run that is on the clock now.
                # The join also keeps a weekly timer's idle gap out of it: the
                # left side requires the unit to actually be running.
                expr = ''
                  systemd_unit_state{state="activating",name=~"restic-backups-.*\\.service|restic-prune-.*\\.service|postgresqlBackup-.*\\.service"} == 1
                    and on (host, name)
                  label_replace(systemd_timer_last_trigger_seconds, "name", "$1.service", "name", "(.+)\\.timer") < time() - 6 * 3600
                '';
                for = "5m";
                labels.severity = "warning";
                annotations = {
                  summary = "{{ $labels.host }}: backup job {{ $labels.name }} running for over 6h";
                  description = "A backup unit has been running far longer than any normal upload; it is probably wedged.";
                };
              }
              {
                alert = "PushgatewayGroupStale";
                # Rustic laptops are excluded: they legitimately go offline for
                # days (travel) and have their own 3-day RusticBackupStale rule.
                expr = ''time() - push_time_seconds{job!~"rustic|timemachine"} > 86400'';
                for = "30m";
                labels.severity = "warning";
                annotations = {
                  summary = "Stale pushgateway group: {{ $labels.job }}/{{ $labels.instance }}";
                  description = "Nothing has pushed to this pushgateway group for over a day; the producer (backup wrapper, proxy check) has gone quiet.";
                };
              }
            ];
          }

          # ZFS storage alerts
          {
            name = "zfs";
            rules = [
              {
                alert = "ZFSPoolMissing";
                expr = ''up{job="zfs"} == 1 unless on(instance) zfs_pool_health'';
                for = "5m";
                labels.severity = "critical";
                annotations = {
                  summary = "ZFS exporter up but no pools found on {{ $labels.instance }}";
                  description = "The ZFS exporter on {{ $labels.instance }} is responding but reports no pool health metrics. This could indicate a disk failure or import issue.";
                };
              }
              {
                alert = "ZFSPoolUnhealthy";
                expr = "zfs_pool_health != 0";
                for = "2m";
                labels.severity = "critical";
                annotations = {
                  summary = "ZFS pool {{ $labels.pool }} unhealthy on {{ $labels.instance }}";
                  description = "The ZFS pool {{ $labels.pool }} on {{ $labels.instance }} is in a degraded or faulted state.";
                };
              }
              {
                alert = "ZFSPoolSpaceWarning";
                expr = "(zfs_pool_allocated_bytes / zfs_pool_size_bytes) * 100 > 80";
                for = "15m";
                labels.severity = "warning";
                annotations = {
                  summary = "ZFS pool {{ $labels.pool }} on {{ $labels.instance }} is {{ $value }}% full";
                  description = "ZFS pool {{ $labels.pool }} is above 80% capacity. ZFS performance degrades significantly above this threshold.";
                };
              }
              {
                alert = "ZfsSnapshotStale";
                # From the sanoid textfile exporter; 0 (never/parse failure)
                # also fires. 25h of slack over the daily cadence.
                expr = "time() - zfs_snapshot_newest_creation_seconds > 90000";
                for = "30m";
                labels.severity = "warning";
                annotations = {
                  summary = "Newest snapshot of {{ $labels.dataset }} on {{ $labels.host }} is stale";
                  description = "sanoid has not produced a snapshot for over 25 hours; snapshotting has silently stalled.";
                };
              }
              {
                alert = "ZfsSnapshotMetricsMissing";
                # Canary per host: one host's series must not hide another's.
                expr = ''
                  up{job="nodes"} == 1
                  and on (host) systemd_unit_state{name="sanoid.timer",state="active"} == 1
                  unless on (host) zfs_snapshot_newest_creation_seconds
                '';
                for = "30m";
                labels.severity = "warning";
                annotations = {
                  summary = "{{ $labels.host }} runs sanoid but zfs_snapshot_newest_creation_seconds is absent";
                  description = "ZfsSnapshotStale cannot fire for this host. Check sanoid-exporter.service and the node-exporter textfile collector.";
                };
              }
              {
                alert = "ZpoolStatusErrors";
                expr = "zfs_pool_status_errors == 1";
                for = "15m";
                labels.severity = "critical";
                annotations = {
                  summary = "zpool status reports errors on {{ $labels.pool }} ({{ $labels.host }})";
                  description = "The pool is accumulating checksum/scrub errors while staying ONLINE — zfs_pool_health alone does not catch this.";
                };
              }
              # core.tjoda's link watchdog (machines/core.tjoda/link-watchdog.nix).
              # It resets the NIC when carrier dies, so the failure it handles is
              # invisible by design — these make each intervention visible after
              # the host is reachable again. Nothing can be scraped while the
              # link is down, so all of these read counters, never live state.
              {
                alert = "LinkWatchdogBounced";
                expr = "increase(link_watchdog_bounce_total[1h]) > 0";
                labels.severity = "warning";
                annotations = {
                  summary = "{{ $labels.host }}: {{ $labels.interface }} carrier died and the watchdog bounced it";
                  description = "The link dropped and did not come back on its own. The interface bounce recovered it. One is a blip; a pattern means the NIC or the cable is failing.";
                };
              }
              {
                alert = "LinkWatchdogRebound";
                # Escalation: the cheap bounce did not work and the card needed a
                # bus-level reset — the same thing a reboot does.
                expr = "increase(link_watchdog_rebind_total[6h]) > 0";
                labels.severity = "critical";
                annotations = {
                  summary = "{{ $labels.host }}: {{ $labels.interface }} needed a PCI reset to come back";
                  description = "Bouncing the interface was not enough; the driver had to be unbound and rebound. Without the watchdog this host would have been unreachable until someone rebooted it. Plan to replace the NIC.";
                };
              }
              {
                alert = "LinkWatchdogFlapping";
                expr = "increase(link_watchdog_carrier_lost_total[24h]) > 3";
                labels.severity = "warning";
                annotations = {
                  summary = "{{ $labels.host }}: {{ $labels.interface }} lost carrier repeatedly in 24h";
                  description = "The link is unstable rather than failing once. The watchdog is papering over hardware that needs attention.";
                };
              }
              {
                alert = "LinkWatchdogMetricsMissing";
                # Canary: the watchdog is the only thing that recovers this host
                # unattended, so it going quiet must page rather than pass green.
                expr = ''absent(link_watchdog_carrier) and on() up{job="nodes", instance=~"core-tjoda.*"} == 1'';
                for = "30m";
                labels.severity = "warning";
                annotations = {
                  summary = "core.tjoda is up but link_watchdog_carrier is absent";
                  description = "The link watchdog timer is not running or its textfile is gone. core.tjoda no longer recovers itself from a dead NIC, and Tjodalyng has no hands.";
                };
              }
              {
                alert = "TimeMachineFlatline";
                # Only Leiden still uses this activity hint. Tjoda reads snapshot history.
                # written_bytes rather than delta(used): TM thinning makes
                # `used` non-monotonic. storage.bassan mirrors storage.ldn but
                # does not sync the timemachine folder, so its empty dataset
                # would flatline-alert forever — exclude it.
                expr = ''max_over_time(zfs_dataset_written_bytes{name="storage/timemachine", host="storage-ldn"}[7d]) == 0'';
                labels.severity = "warning";
                annotations = {
                  summary = "No Time Machine writes to {{ $labels.name }} for 7 days";
                  description = "A laptop has silently stopped backing up over samba, or the share is broken.";
                };
              }
              {
                alert = "ZFSPoolSpaceCritical";
                expr = "(zfs_pool_allocated_bytes / zfs_pool_size_bytes) * 100 > 90";
                for = "5m";
                labels.severity = "critical";
                annotations = {
                  summary = "ZFS pool {{ $labels.pool }} on {{ $labels.instance }} is {{ $value }}% full";
                  description = "ZFS pool {{ $labels.pool }} is above 90% capacity. Immediate action required.";
                };
              }
            ];
          }

          # SMART disk health alerts
          {
            name = "smartctl";
            rules = [
              {
                alert = "SMARTDiskUnhealthy";
                expr = "smartctl_device_smart_status != 1";
                for = "1m";
                labels.severity = "critical";
                annotations = {
                  summary = "SMART reports disk {{ $labels.device }} unhealthy on {{ $labels.instance }}";
                  description = "SMART self-assessment on {{ $labels.device }} ({{ $labels.model_name }}) indicates the disk is failing.";
                };
              }
              {
                alert = "SMARTDiskTemperature";
                # NVMe runs hot by design and reports a composite temperature;
                # 55C is a spinning-rust/SATA number and false-positives on it.
                # gigabuilder's Kingston SNV3S500G warns at 75C and throttles at
                # 80C (its own Warning/Critical Comp. Temp. Thresholds), so 70C
                # still leaves room to act before the drive complains.
                expr = ''
                  smartctl_device_temperature{temperature_type="current",device!~"nvme.*"} > 55
                  or
                  smartctl_device_temperature{temperature_type="current",device=~"nvme.*"} > 70
                '';
                for = "15m";
                labels.severity = "warning";
                annotations = {
                  summary = "Disk {{ $labels.device }} on {{ $labels.instance }} is {{ $value }}C";
                  description = "Disk temperature on {{ $labels.device }} ({{ $labels.model_name }}) has been high for more than 15 minutes (limit 55C, or 70C for NVMe).";
                };
              }
            ]
            ++ smartctlMissingRules
            ++ sdCardWriteRules;
          }

          # Network and connectivity alerts
          {
            name = "network";
            rules = [
              {
                alert = "TjodaPingDown";
                expr = ''probe_success{job="tjoda-ping"} == 0'';
                for = "10m";
                labels.severity = "warning";
                annotations = {
                  summary = "Tjoda device {{ $labels.instance }} unreachable for 10m";
                  description = "A device in Tjodalyng (Unifi networking) has not responded for over 10 minutes.";
                };
              }
              {
                alert = "HttpsProbeDown";
                expr = ''probe_success{job=~"https-probes|gw-probes.*"} == 0'';
                for = "5m";
                labels.severity = "critical";
                annotations = {
                  summary = "HTTPS probe failed for {{ $labels.instance }}";
                  description = "The public HTTPS endpoint {{ $labels.instance }} has been unreachable or returning errors for more than 5 minutes.";
                };
              }
              {
                alert = "MailPortDown";
                expr = ''probe_success{job="mail-probes"} == 0'';
                for = "5m";
                labels.severity = "critical";
                annotations = {
                  summary = "Mail does not answer on {{ $labels.instance }}";
                  description = "The port is closed, does not speak its protocol, or its certificate is not valid for the name. Port 25 is mail from other servers, which wait and later bounce it; 465 and 993 are the mail apps.";
                };
              }
              # Stalwart series names: crates/trc/src/event/enums_impl.rs. It leaves
              # out a counter that is zero, so only the queue can have a canary.
              {
                alert = "StalwartQueueStuck";
                # Mail normally leaves in seconds, so a queue that stays filled holds old mail.
                expr = "stalwart_queue_messages > 0";
                for = "3h";
                labels.severity = "warning";
                annotations = {
                  summary = "The mail queue on {{ $labels.host }} has not been empty for 3 hours";
                  description = "{{ $value }} message(s) wait, for one bad receiver or for all. See the queue in /admin, or `journalctl -u stalwart -g rescheduled`.";
                };
              }
              {
                alert = "StalwartQueueBacklog";
                expr = "stalwart_queue_messages > 20";
                for = "30m";
                labels.severity = "warning";
                annotations = {
                  summary = "{{ $value }} messages in the mail queue on {{ $labels.host }}";
                  description = "Delivery fails widely, or an account sends spam. See the queue in /admin.";
                };
              }
              {
                alert = "StalwartMailBouncing";
                # increase() misses the first value of a counter that was not there before.
                expr = ''
                  increase(stalwart_delivery_dsn_perm_fail_total[1h]) > 5
                  or (stalwart_delivery_dsn_perm_fail_total unless stalwart_delivery_dsn_perm_fail_total offset 1h) > 5
                '';
                labels.severity = "warning";
                annotations = {
                  summary = "More than 5 messages bounced on {{ $labels.host }} within an hour";
                  description = "Receivers refuse our mail for good: a blocklist, broken SPF or DKIM, or an account that sends spam. `journalctl -u stalwart -g DSN` has their answers.";
                };
              }
              {
                alert = "StalwartMetricsMissing";
                # Without a valid licence Stalwart does not export its queue.
                expr = ''absent(stalwart_queue_messages{job="stalwart"}) and on() up{job="stalwart"} == 1'';
                for = "15m";
                labels = {
                  severity = "warning";
                  target = "mail-giga";
                };
                annotations = {
                  summary = "Stalwart is up but stalwart_queue_messages is absent";
                  description = "The licence is not valid, or an upgrade renamed the metric. The queue alerts are blind until fixed.";
                };
              }
              {
                alert = "TailnetServiceDown";
                expr = ''probe_success{job=~"tailnet-probes|tcp-probes|inference-probes"} == 0'';
                for = "10m";
                labels.severity = "warning";
                annotations = {
                  summary = "Tailnet service {{ $labels.instance }} not responding";
                  description = "Convenience-tier service is down: dead tsnet node, expired node key, broken Serve mapping, or the backend itself.";
                };
              }
              {
                alert = "InferenceModelUnhealthy";
                expr = "llm_inference_probe_success == 0 or time() - llm_inference_probe_timestamp_seconds > 7200";
                for = "10m";
                labels.severity = "warning";
                annotations = {
                  summary = "Inference probe failed or stopped for {{ $labels.model }} on {{ $labels.host }}";
                  description = "The model failed its last generation probe or has not been checked in two hours. Check inference-healthcheck.service and ollama.service.";
                };
              }
              # rpi5.ldn parked (flake.nix); restore with it.
              # {
              #   alert = "InferenceMetricsMissing";
              #   expr = ''
              #     absent(llm_inference_probe_success{service="llm-rpi5", model="qwen3.5:2b-q4_K_M"})
              #     or absent(llm_inference_probe_timestamp_seconds{service="llm-rpi5", model="qwen3.5:2b-q4_K_M"})
              #     or absent(llm_inference_probe_success{service="llm-rpi5", model="gemma4:e2b-it-q4_K_M"})
              #     or absent(llm_inference_probe_timestamp_seconds{service="llm-rpi5", model="gemma4:e2b-it-q4_K_M"})
              #   '';
              #   for = "1h";
              #   labels = {
              #     severity = "warning";
              #     target = "rpi5-ldn";
              #   };
              #   annotations = {
              #     summary = "Inference metrics are missing for {{ $labels.model }}";
              #     description = "The model probe metric is absent. Check inference-healthcheck.timer and the node-exporter textfile collector on rpi5-ldn.";
              #   };
              # }
              {
                alert = "DeadmanNotifierUnreachable";
                expr = ''probe_success{job="deadman-transport"} == 0'';
                for = "10m";
                labels.severity = "warning";
                annotations = {
                  summary = "core.oracldn cannot reach hc-ping.com";
                  description = "The Watchdog and litestream heartbeat cannot ping the out-of-band dead-man; if the pipeline dies now, nothing will notice. Check egress/DNS, or healthchecks.io status.";
                };
              }
              {
                alert = "TailscaledRouteApprovalPending";
                # Advertised routes that were never approved (e.g. after a
                # gateway re-auth): LAN/subnet sites become unreachable while
                # every other signal stays green. Both gauges are registered at
                # startup (source-verified, ipn/ipnlocal/local.go) so they read 0
                # on non-routers — the expr self-selects the subnet routers.
                # Needs the tcp:5252 tailnet ACL for the tailscaled scrape.
                expr = "tailscaled_advertised_routes - tailscaled_approved_routes > 0";
                for = "15m";
                labels.severity = "critical";
                annotations = {
                  summary = "{{ $labels.host }}: {{ $value }} advertised route(s) not approved";
                  description = "A subnet router is advertising routes the control plane has not approved; the LAN/subnet behind it is unreachable over the tailnet.";
                };
              }
              {
                record = "stalwart:spam_deliveries";
                expr = ''sum by (window) (stalwart_watch_events{target="mail-giga",event=~"junk|normal"})'';
              }
              {
                record = "stalwart:junk_fraction";
                expr = ''
                  sum by (window) (stalwart_watch_events{target="mail-giga",event="junk"})
                  / clamp_min(stalwart:spam_deliveries, 1)
                '';
              }
              {
                alert = "StalwartSpamWatchStale";
                expr = ''
                  absent(max(stalwart_watch_collected_seconds{target="mail-giga"}))
                  or time() - max(stalwart_watch_collected_seconds{target="mail-giga"}) > 5400
                '';
                for = "5m";
                labels = {
                  severity = "warning";
                  target = "mail-giga";
                };
                annotations = {
                  summary = "Spam monitoring stopped on mail-giga";
                  description = "Check stalwart-spam-watch.timer and the node exporter textfile collector. No fresh data for 90 minutes.";
                };
              }
              {
                alert = "StalwartSpamTrainingUnhealthy";
                expr = ''
                  absent(max(stalwart_watch_last_training_seconds{target="mail-giga"}))
                  or time() - max(stalwart_watch_last_training_seconds{target="mail-giga"}) > 50400
                  or sum(stalwart_watch_events{target="mail-giga",window="6h",event=~"missing_sample|not_ready"}) > 0
                '';
                for = "10m";
                labels = {
                  severity = "warning";
                  target = "mail-giga";
                };
                annotations = {
                  summary = "Check the local spam classifier on mail-giga";
                  description = "Training is overdue or reported a problem. Check the Stalwart training journal and sample counts.";
                };
              }
              {
                alert = "StalwartAiErrors";
                expr = ''
                  sum(stalwart_watch_events{target="mail-giga",window="6h",event="api_error"}) >= 3
                  or sum(stalwart_watch_events{target="mail-giga",window="6h",event=~"breaker|unknown_mode"}) > 0
                '';
                for = "5m";
                labels = {
                  severity = "warning";
                  target = "mail-giga";
                };
                annotations = {
                  summary = "Stalwart AI scoring errors on mail-giga";
                  description = "Check AI availability and the configured mode. Local spam filtering can still work.";
                };
              }
              {
                alert = "StalwartAiShadow";
                expr = ''
                  sum(stalwart_watch_events{target="mail-giga",window="6h",event="shadow"}) > 0
                  and sum(stalwart_watch_events{target="mail-giga",window="6h",event="automatic"}) == 0
                '';
                for = "7h";
                labels = {
                  severity = "warning";
                  target = "mail-giga";
                };
                annotations = {
                  summary = "Stalwart AI verdicts only in shadow mode";
                  description = "Check SpamAi.mode on mail-giga and confirm whether scoring was paused deliberately.";
                };
              }
              {
                alert = "StalwartJunkSpike";
                expr = ''
                  sum(stalwart:spam_deliveries{window="24h"}) >= 50
                  and sum(stalwart:spam_deliveries{window="prior24h"}) >= 50
                  and sum(stalwart:junk_fraction{window="24h"}) > 2 * sum(stalwart:junk_fraction{window="prior24h"})
                  and sum(stalwart:junk_fraction{window="24h"}) > 0.15 + sum(stalwart:junk_fraction{window="prior24h"})
                '';
                for = "30m";
                labels = {
                  severity = "warning";
                  target = "mail-giga";
                };
                annotations = {
                  summary = "Junk share rose sharply on mail-giga";
                  description = "Compare the last two days and check user corrections. A spam campaign can also increase this share.";
                };
              }
              {
                alert = "MailRoundTripStale";
                # Two missed runs of mail-roundtrip.timer, and time for a slow one.
                expr = ''
                  time() - mail_roundtrip_last_success_timestamp_seconds > 5400
                  or absent(mail_roundtrip_last_success_timestamp_seconds{leg="mx"})
                '';
                for = "15m";
                labels = {
                  severity = "critical";
                  # Measured on this host, but about that one.
                  target = "mail-giga";
                };
                annotations = {
                  summary = "Test mail does not get through mail.giga ({{ $labels.leg }})";
                  description = "Leg mx is mail from the internet to our MX, out is our user to an outside provider, in is that provider to us. No success for 90 minutes, or the probe never ran: `journalctl -u mail-roundtrip` on core.oracldn, then the Stalwart journal.";
                };
              }
              {
                alert = "PostfixQueueBacklog";
                expr = ''postfix_showq_message_size_bytes_count{queue="deferred"} > 100'';
                for = "30m";
                labels.severity = "warning";
                annotations = {
                  summary = "{{ $labels.host }}: {{ $value }} deferred mails in the postfix queue";
                  description = "The relay path (smtp.fap.no) is failing; alert emails and cron mail are silently piling up.";
                };
              }
              {
                alert = "SmartPlugTelemetryDown";
                # Only homewizard emits per-target probe_success. The tasmota
                # exporter has none — it answers /probe with HTTP 200 and cached
                # values for ANY target (even a bogus one), so a plug going
                # offline is invisible in metrics. Detecting a dead tasmota plug
                # needs the exporter to emit probe_success; until then this is
                # scoped to homewizard so it actually fires instead of matching
                # zero tasmota series.
                expr = ''probe_success{job="homewizard"} == 0'';
                for = "10m";
                labels.severity = "warning";
                annotations = {
                  summary = "No response from {{ $labels.instance }}";
                  description = "P1 meter unreachable — device offline or the LDN subnet route is broken.";
                };
              }
              {
                alert = "TlsCertExpiringSoon";
                expr = ''probe_ssl_earliest_cert_expiry{job=~"https-probes|mail-probes"} - time() < 14 * 86400'';
                for = "1h";
                labels.severity = "warning";
                annotations = {
                  summary = "TLS cert for {{ $labels.instance }} expires in less than 14 days";
                  description = "The TLS certificate for {{ $labels.instance }} will expire soon. Check ACME renewal.";
                };
              }
              {
                alert = "TlsCertExpiryCritical";
                expr = ''probe_ssl_earliest_cert_expiry{job=~"https-probes|mail-probes"} - time() < 3 * 86400'';
                for = "10m";
                labels.severity = "critical";
                annotations = {
                  summary = "TLS cert for {{ $labels.instance }} expires in less than 3 days";
                  description = "The TLS certificate for {{ $labels.instance }} is about to expire. ACME renewal may be broken.";
                };
              }
              {
                alert = "TlsShortCertExpiring";
                # Renewal starts at half of the 160 h lifetime. Bare addresses
                # only: names have ordinary certificates, which https-probes watches.
                expr = ''probe_ssl_earliest_cert_expiry{job=~"gw-probes.*",instance=~"https://[0-9[].*"} - time() < 48 * 3600'';
                for = "10m";
                labels.severity = "critical";
                annotations = {
                  summary = "Short-lived TLS cert for {{ $labels.instance }} expires in less than 48 hours";
                  description = "Check acme-order-renew-gw-ip.service on gw.giga, then whether nginx reloaded.";
                };
              }
              {
                alert = "NetworkInterfaceErrors";
                expr = "rate(node_network_receive_errs_total[5m]) + rate(node_network_transmit_errs_total[5m]) > 0";
                for = "15m";
                labels.severity = "warning";
                annotations = {
                  summary = "Network errors on {{ $labels.device }} ({{ $labels.instance }})";
                  description = "Network interface {{ $labels.device }} on {{ $labels.instance }} has been experiencing errors for more than 15 minutes.";
                };
              }
              {
                alert = "SmokepingPacketLoss";
                expr = ''
                  (1 - rate(smokeping_response_duration_seconds_count[5m])
                  / rate(smokeping_requests_total[5m])) > 0.1
                '';
                for = "15m";
                labels.severity = "warning";
                annotations = {
                  summary = "Packet loss >10% to {{ $labels.exported_host }} from {{ $labels.instance }}";
                  description = "Smokeping is detecting sustained packet loss to {{ $labels.exported_host }}.";
                };
              }
              {
                alert = "SmokepingTargetDown";
                expr = "rate(smokeping_response_duration_seconds_count[5m]) == 0 and rate(smokeping_requests_total[5m]) > 0";
                for = "15m";
                labels.severity = "critical";
                annotations = {
                  summary = "100% packet loss to {{ $labels.exported_host }} from {{ $labels.instance }}";
                  description = "Smokeping is detecting complete packet loss to {{ $labels.exported_host }} for more than 15 minutes.";
                };
              }
            ];
          }

          # Application-level alerts
          {
            name = "application";
            rules = [
              # Labels verified against MCPHub's metricsService/metricsController.
              # oauth_required counts too: it waits on an admin in the dashboard.
              # Summed over status and type, so an upstream moving between
              # connecting and disconnected does not restart the timer.
              {
                alert = "MCPHubUpstreamNotConnected";
                expr = ''sum without (status, type) (mcphub_servers_total{status!="connected"}) > 0'';
                for = "30m";
                labels.severity = "warning";
                annotations = {
                  summary = "{{ $value }} MCPHub upstream(s) not connected";
                  description = "Upstreams are unavailable through the hub at https://mcp-gate.dalby.ts.net. Check the server list in the dashboard and journalctl -u mcphub on mcp-giga.";
                };
              }
              # Metric names verified against the pinned litestream 0.5.11
              # source (db.go, internal/internal.go). The replica_operation
              # counters cover the S3/garage path (expired creds, unreachable
              # endpoint); sync counters cover the local WAL sync.
              # The hub resets the gauge every scrape, so an empty catalog would
              # leave the alert above silent.
              {
                alert = "MCPHubNoUpstreams";
                expr = ''up{job="mcphub"} == 1 unless on(job, instance) count by (job, instance) (mcphub_servers_total)'';
                for = "30m";
                labels.severity = "warning";
                annotations = {
                  summary = "MCPHub reports no upstream servers";
                  description = "The hub is up but mcphub_servers_total is gone: the server list is empty or the metric was renamed. Check journalctl -u mcphub on mcp-giga.";
                };
              }
              # A typo in one grant locks that caller out, and only the gate knows.
              {
                alert = "MCPGateRightsUnknown";
                expr = ''increase(mcp_gate_requests_total{outcome="unknown"}[15m]) > 0'';
                for = "5m";
                labels.severity = "warning";
                annotations = {
                  summary = "mcp-gate refuses a caller whose rights it cannot read";
                  description = "A kradalby.no/cap/mcphub value in the tailnet policy does not parse, or tailscaled does not say who calls. journalctl -u mcp-gate on mcp-giga names the device and the error.";
                };
              }
              {
                alert = "LitestreamReplicaOpErrors";
                expr = "increase(litestream_replica_operation_errors_total[15m]) > 0";
                for = "5m";
                labels.severity = "critical";
                labels.target = "core-tjoda"; # depends on garage (s3-tjoda)
                annotations = {
                  summary = "Litestream replica operations failing on {{ $labels.instance }}";
                  description = "Litestream S3 replica operations have been failing for 15 minutes. Check garage reachability and the host's credentials in secrets/litestream-<my.litestream.location>.age (default: the first label of its domain).";
                };
              }
              {
                alert = "LitestreamSyncErrors";
                expr = "increase(litestream_sync_error_count[15m]) > 0";
                for = "5m";
                labels.severity = "critical";
                labels.target = "core-tjoda"; # depends on garage (s3-tjoda)
                annotations = {
                  summary = "Litestream local sync failing for {{ $labels.db }}";
                  description = "Litestream cannot sync the local database {{ $labels.db }}; replication is stalled.";
                };
              }
              {
                alert = "LitestreamVerifyErrors";
                expr = "increase(litestream_compaction_verify_error_count[6h]) > 0";
                for = "5m";
                labels.severity = "critical";
                labels.target = "core-tjoda"; # depends on garage (s3-tjoda)
                annotations = {
                  summary = "Litestream compaction verification failed on {{ $labels.instance }}";
                  description = "Litestream compaction verification errors indicate the replica may not be restorable.";
                };
              }
              {
                alert = "LitestreamMetricsMissing";
                # Canary against metric renames: a future litestream bump that
                # renames its metrics must page, not silently go green.
                expr = ''up{job="litestream"} == 1 unless on (job, instance) litestream_sync_count{job="litestream"}'';
                for = "15m";
                labels.severity = "critical";
                annotations = {
                  summary = "Litestream exporter on {{ $labels.instance }} is up but litestream_sync_count is absent";
                  description = "Litestream sync metrics disappeared on this host (metric rename or database configuration failure); its replication alerts are blind.";
                };
              }
              {
                alert = "LitestreamRestoreStale";
                # litestream-restore-test stamps this on a clean weekly restore
                # + integrity check (textfile collector). >2 weeks means the
                # test has been failing or the timer stopped — a replica we
                # can no longer prove is restorable.
                expr = "time() - litestream_restore_test_last_success_seconds > 14 * 86400";
                for = "1h";
                labels.severity = "warning";
                annotations = {
                  summary = "Litestream has not passed a restore test in over two weeks";
                  description = "The weekly restore + integrity check has not succeeded recently; the sqlite replicas may not be restorable. Check litestream-restore-test.service.";
                };
              }
              {
                alert = "LitestreamRestoreNeverTested";
                # LitestreamRestoreStale needs a first success to age.
                expr = ''up{job="litestream"} unless on (host) litestream_restore_test_last_success_seconds'';
                for = "1d";
                labels.severity = "warning";
                annotations = {
                  summary = "Litestream on {{ $labels.host }} has no passed restore test on record";
                  description = "No restore of its replicas has been proven. Run litestream-restore-test.service on the host and check its log.";
                };
              }
              {
                alert = "GhdlScrapeStale";
                # Per-source freshness: a source (github_release/dockerhub/ghcr)
                # that stops updating while the exporter is still up — e.g. the
                # GHCR HTML scrape breaking — goes stale after 36h (daily scrape
                # plus margin).
                expr = "time() - ghdl_last_success_timestamp > 36 * 3600";
                for = "1h";
                labels.severity = "warning";
                annotations = {
                  summary = "ghdl source {{ $labels.source }} is stale";
                  description = "ghdl has not had a successful {{ $labels.source }} collection in over 36h. The source API or scrape may have broken.";
                };
              }
              {
                alert = "GhdlMetricsMissing";
                # Canary against metric renames: exporter up but the health
                # metric gone (version bump, or no collection ever succeeded).
                expr = ''absent(ghdl_last_success_timestamp) and on() up{job="ghdl"} == 1'';
                for = "15m";
                labels.severity = "warning";
                annotations = {
                  summary = "ghdl is up but ghdl_last_success_timestamp is absent";
                  description = "The ghdl metric names changed (version bump?), or no collection has ever succeeded. All ghdl freshness alerts are blind until fixed.";
                };
              }
              # Syncthing folder states verified against pinned 2.0.15 source:
              # 0=idle … 8=error (lib/model/folderstate.go).
              {
                alert = "SyncthingFolderError";
                expr = "syncthing_model_folder_state == 8";
                for = "15m";
                labels.severity = "critical";
                annotations = {
                  summary = "Syncthing folder {{ $labels.folder }} on {{ $labels.host }} is in error state";
                  description = "The folder has stopped syncing; restic is snapshotting stale data until this is fixed.";
                };
              }
              {
                alert = "SyncthingFolderStuck";
                expr = "min_over_time(syncthing_model_folder_state[6h]) > 0";
                labels.severity = "warning";
                annotations = {
                  summary = "Syncthing folder {{ $labels.folder }} on {{ $labels.host }} not idle for 6h";
                  description = "The folder has been scanning/syncing continuously for 6 hours — likely wedged.";
                };
              }
              {
                alert = "SyncthingFolderConflicts";
                expr = "increase(syncthing_model_folder_conflicts_total[1h]) > 0";
                labels.severity = "warning";
                annotations = {
                  summary = "New syncthing conflicts in {{ $labels.folder }} on {{ $labels.host }}";
                  description = "Conflicting edits are being shelved as .sync-conflict files; someone should reconcile them.";
                };
              }
              {
                alert = "SyncthingNoConnections";
                expr = "sum by (host, instance) (syncthing_connections_active) == 0";
                for = "12h";
                labels.severity = "warning";
                annotations = {
                  summary = "Syncthing {{ $labels.instance }} has had no connected peers for 12h";
                  description = "Nothing is syncing with this instance. Laptop peers sleep — hence the long fuse — but half a day of isolation on a server instance is real.";
                };
              }
              {
                alert = "GarageUnhealthy";
                expr = "cluster_healthy == 0";
                for = "5m";
                labels.severity = "critical";
                annotations = {
                  summary = "Garage on {{ $labels.host }} reports unhealthy";
                  description = "Garage is the litestream replica target — sqlite replication is failing while this is down.";
                };
              }
              {
                alert = "PostgreSQLDown";
                expr = "pg_up == 0";
                for = "2m";
                labels.severity = "critical";
                annotations = {
                  summary = "PostgreSQL is down on {{ $labels.instance }}";
                  description = "The PostgreSQL database on {{ $labels.instance }} is unreachable.";
                };
              }
              {
                alert = "PostgreSQLHighConnections";
                # The exporter splits clients by database, state and user.
                # Idle clients also consume max_connections; workers do not.
                expr = ''sum without (datname, state, usename, application_name, backend_type, wait_event_type, wait_event) (pg_stat_activity_count{job="postgres",backend_type="client backend"}) > 80'';
                for = "5m";
                labels.severity = "warning";
                annotations = {
                  summary = "PostgreSQL connections high on {{ $labels.instance }}: {{ $value }}";
                  description = "PostgreSQL on {{ $labels.instance }} has more than 80 client connections (default max is 100).";
                };
              }
              {
                alert = "OracleCostNonZero";
                expr = "oci_usage_month_total > 0";
                for = "15m";
                labels.severity = "critical";
                annotations = {
                  summary = "Oracle account {{ $labels.account }} has spent {{ $value }} this month";
                  description = "Oracle Cloud account {{ $labels.account }} reports nonzero cost this month; something has left the Always Free tier.";
                };
              }
              {
                alert = "OracleUsageStale";
                # Covers both failing queries and a wedged poller; the
                # exporter refreshes hourly on success.
                expr = "time() - oci_usage_last_success_seconds > 3 * 3600";
                for = "15m";
                labels.severity = "warning";
                annotations = {
                  summary = "Oracle usage data for {{ $labels.account }} is stale";
                  description = "The OCI usage exporter has not had a successful usage query for account {{ $labels.account }} in over 3 hours.";
                };
              }
              {
                alert = "OracleUsageMetricsMissing";
                # oci_usage_up exists even when an account's first query fails,
                # before cost/last_success are created. Keep a scrape-level
                # canary too, in case the whole metric family disappears.
                expr = ''
                  ((oci_usage_up{job="oci-usage"}
                    unless on (job, instance, account) oci_usage_month_total{job="oci-usage"})
                    and on (job, instance) up{job="oci-usage"} == 1)
                  or (up{job="oci-usage"} == 1
                    unless on (job, instance) (oci_usage_month_total{job="oci-usage"} or oci_usage_up{job="oci-usage"}))
                '';
                for = "1h";
                labels.severity = "warning";
                annotations = {
                  summary = "OCI usage metrics missing{{ if $labels.account }} for {{ $labels.account }}{{ end }} on {{ $labels.instance }}";
                  description = "oci_usage_month_total is absent for this account or scrape while the exporter is up; the Oracle cost and staleness alerts are blind.";
                };
              }
              {
                alert = "GithubStarFeedStale";
                # GitHub's feed holds only hours of activity, so a long outage
                # loses stars for good. The gauge is 0 until the first success.
                expr = ''
                  time() - github_star_feed_last_success_timestamp_seconds > 3600
                  or absent(github_star_feed_last_success_timestamp_seconds)
                '';
                for = "15m";
                labels.severity = "warning";
                annotations = {
                  summary = "github-star-feed cannot read the GitHub feed";
                  description = "No successful poll of the GitHub private feed for over an hour; stars older than the feed's window are lost. A 401 means the token is revoked: replace the URL in secrets/github-star-feed.age. journalctl -u github-star-feed says why.";
                };
              }
              {
                alert = "EnergydSupplierStale";
                # Delivery runs about a day late, so a day's midnight is two days
                # old just before the next one lands; four means NextEnergy has
                # stopped answering. A known cause has its own alert. This is the
                # only general one: energyd fills the missed days itself.
                expr = ''
                  (
                    time() - energyd_newest_supplier_day_timestamp_seconds > 4 * 86400
                    or absent(energyd_newest_supplier_day_timestamp_seconds)
                  )
                  unless on () (energyd_supplier_protocol_changed == 1 or energyd_supplier_login_blocked == 1)
                '';
                for = "12h";
                labels.severity = "warning";
                annotations = {
                  summary = "NextEnergy data is stale";
                  description = "energyd has no NextEnergy day newer than four days, so costs are computed estimates only. journalctl -u energyd says why; no credentials in secrets/energyd.age looks the same. After a fix energyd fills up to 60 days itself, and energyd-backfill fills older ones.";
                };
              }
              {
                alert = "EnergydLoginBlocked";
                # energyd stops trying after one rejection, because retrying a bad
                # password could lock the account. Fixing it needs a person.
                expr = "energyd_supplier_login_blocked == 1";
                for = "5m";
                labels.severity = "warning";
                annotations = {
                  summary = "NextEnergy rejected the login";
                  description = "energyd stopped logging in for a day so it cannot lock the account. Check secrets/energyd.age, then run systemctl start energyd-unblock and restart energyd.";
                };
              }
              {
                alert = "EnergydProtocolChanged";
                # energyd adopts a new apiVersion by itself, so this means a
                # renamed action or a reply whose fields moved. Nothing is stored
                # from such a reply.
                expr = "energyd_supplier_protocol_changed == 1";
                for = "10m";
                labels.severity = "warning";
                annotations = {
                  summary = "NextEnergy changed its app and energyd cannot adapt";
                  description = "journalctl -u energyd names the action or field that changed. Update pkgs/energyd/nextenergy/client.go as its README says; missed days up to 60 back are then filled automatically.";
                };
              }
              {
                alert = "EnergydTomorrowPricesMissing";
                # Prices publish around 12:00 UTC. PromQL has UTC hours only, and
                # the window ends before local midnight, when "tomorrow" rolls over
                # and is empty again by nature.
                expr = "energyd_tomorrow_price_hours == 0 and on () (hour() >= 14 and hour() < 22)";
                for = "1h";
                labels.severity = "warning";
                annotations = {
                  summary = "Tomorrow's energy prices are missing";
                  description = "energyd has no prices for tomorrow two hours after the market result. Ask EnergyZero for tomorrow's date by hand: if it answers with rows, pkgs/energyd/collect no longer reads them; if not, it is late and energyd keeps trying.";
                };
              }
              {
                alert = "EnergydSourceStale";
                # Thresholds follow each source's cadence. The absent() arm is the
                # canary for a rename or a source that never once succeeded.
                # NextEnergy is judged by its newest day in EnergydSupplierStale.
                expr = ''
                  time() - energyd_source_last_success_timestamp_seconds{source="meter"} > 1800
                  or time() - energyd_source_last_success_timestamp_seconds{source="prices"} > 3 * 3600
                  or time() - energyd_source_last_success_timestamp_seconds{source="weather"} > 2 * 86400
                  or absent(energyd_source_last_success_timestamp_seconds{source="meter"})
                  or absent(energyd_source_last_success_timestamp_seconds{source="prices"})
                  or absent(energyd_source_last_success_timestamp_seconds{source="weather"})
                '';
                for = "15m";
                labels.severity = "warning";
                annotations = {
                  summary = "energyd source {{ $labels.source }} is stale";
                  description = "energyd has not read {{ $labels.source }} successfully within its normal cadence. Check the service log.";
                };
              }
              {
                alert = "EnergydComputedDrift";
                # Computed electricity tracks NextEnergy within a fraction of a
                # percent. A lasting gap means a rate or the price feed moved.
                expr = "energyd_computed_error_ratio > 0.05";
                for = "2d";
                labels.severity = "warning";
                annotations = {
                  summary = "Computed energy cost has drifted from NextEnergy's";
                  description = "Computed electricity differs from NextEnergy's figures by {{ $value | humanizePercentage }} over the last week.";
                };
              }
              {
                alert = "ResticBackupStale";
                # The `> 0` guard: systemd reports LastTriggerUSec=0 for a
                # timer that has not fired since boot, so `time() - 0` looks
                # infinitely stale and every reboot false-paged until the next
                # tick. A timer that never fires is still covered by
                # ResticBackupNotSucceeding and ResticRepoNoNewSnapshots.
                expr = ''
                  time() - systemd_timer_last_trigger_seconds{name=~"restic-backups-.*\\.timer",name!~"restic-backups-jotta\\.timer"} > 2 * 3600
                  and systemd_timer_last_trigger_seconds{name=~"restic-backups-.*\\.timer",name!~"restic-backups-jotta\\.timer"} > 0
                '';
                for = "30m";
                labels.severity = "critical";
                annotations = {
                  summary = "Restic backup {{ $labels.name }} stale on {{ $labels.instance }}";
                  description = "The restic backup timer {{ $labels.name }} on {{ $labels.instance }} has not triggered in over 2 hours (expected: hourly).";
                };
              }
              {
                alert = "SensorPipelineSilent";
                # Catches the whole class of "exporter up, broker empty" breaks
                # (wrong broker, z2m dead, zigbee radio wedged).
                expr = "sum(increase(sensor_message_total[1h])) == 0 or absent(sensor_message_total)";
                for = "30m";
                labels.severity = "warning";
                annotations = {
                  summary = "No zigbee sensor messages for over an hour";
                  description = "mqtt-exporter on home-ldn is not seeing any messages; zigbee2mqtt, its broker, or the exporter subscription is broken.";
                };
              }
              {
                alert = "ResticBackupStaleJotta";
                # See ResticBackupStale for why the `> 0` guard is needed.
                expr = ''
                  time() - systemd_timer_last_trigger_seconds{name=~"restic-backups-jotta\\.timer"} > 4 * 3600
                  and systemd_timer_last_trigger_seconds{name=~"restic-backups-jotta\\.timer"} > 0
                '';
                for = "30m";
                labels.severity = "critical";
                annotations = {
                  summary = "Restic Jottacloud backup {{ $labels.name }} stale on {{ $labels.instance }}";
                  description = "The Jottacloud restic backup timer {{ $labels.name }} on {{ $labels.instance }} has not triggered in over 4 hours (expected: hourly, but rclone uploads can be slow).";
                };
              }
              # Backup TRUTH: the timer alerts above only prove the timer
              # fired. restic-jobs.nix pushes a success timestamp after every
              # completed run; a backup that runs-and-fails hourly goes stale
              # here while the timer alert stays green.
              {
                alert = "ResticBackupNotSucceeding";
                expr = ''time() - restic_backup_last_success_timestamp_seconds{repo!="jotta"} > 3 * 3600'';
                for = "30m";
                labels.severity = "critical";
                annotations = {
                  summary = "Restic {{ $labels.repo }} on {{ $labels.instance }}: no successful backup for 3h";
                  description = "The backup unit is firing but not completing successfully (hourly schedule expected). Check the unit log; ServiceFailed may have details.";
                };
              }
              {
                alert = "ResticBackupNotSucceedingJotta";
                expr = ''time() - restic_backup_last_success_timestamp_seconds{repo="jotta"} > 8 * 3600'';
                for = "30m";
                labels.severity = "critical";
                annotations = {
                  summary = "Restic jotta on {{ $labels.instance }}: no successful offsite backup for 8h";
                  description = "This host's Jottacloud offsite job has not completed; slow rclone uploads get 8h of slack, silence beyond that is real.";
                };
              }
              {
                alert = "ResticBackupNeverSucceeded";
                # The age rules above need a first success. A new host's job that
                # never had one, or never got it to the pushgateway, is silent.
                expr = ''
                  label_replace(
                    label_replace(systemd_unit_state{name=~"restic-backups-.+\\.timer",state="active"} == 1, "repo", "$1", "name", "restic-backups-(.+)\\.timer"),
                    "instance", "$1", "instance", "([^:]+):.*"
                  )
                  unless on (instance, repo) restic_backup_last_success_timestamp_seconds
                '';
                for = "6h";
                labels.severity = "critical";
                annotations = {
                  summary = "Restic {{ $labels.repo }} on {{ $labels.instance }}: no successful backup on record";
                  description = "The backup timer is active, but no success ever reached the pushgateway. Check that the repository exists (restic-{{ $labels.repo }} init) and the unit log.";
                };
              }
              {
                alert = "ResticBackupPartial";
                # Exit 3 counts as unit success (vanished files — routine on
                # live homedirs) but means some paths were not read. A full day
                # of nothing-but-3 is a PERSISTENTLY unreadable path (perms
                # regression): the success stamp keeps everything green while
                # that path is never backed up.
                expr = "min_over_time(restic_backup_last_exit_status[24h]) == 3";
                for = "1h";
                labels.severity = "warning";
                annotations = {
                  summary = "Restic {{ $labels.repo }} on {{ $labels.instance }}: every backup partial for 24h";
                  description = "Every run in the last day exited 3 (some source files unreadable) — a path is persistently not being backed up. Check unit logs for the skipped files.";
                };
              }
              {
                alert = "ResticBackupMetricsMissing";
                # Canary against the metric being renamed or the pushgateway
                # wiped: without it the ResticBackupNotSucceeding* thresholds can
                # never fire and every repo goes silently green (rustic/litestream
                # /ghdl already guard themselves this way). Guard the offsite jotta
                # class separately so a healthy local repo can't mask a wiped one.
                expr = ''absent(restic_backup_last_success_timestamp_seconds{repo="jotta"}) or absent(restic_backup_last_success_timestamp_seconds{repo!="jotta"})'';
                for = "6h";
                labels.severity = "warning";
                annotations = {
                  summary = "restic backup success metric is missing";
                  description = "No restic_backup_last_success_timestamp_seconds series for one or more repo classes — metric renamed or pushgateway wiped, so ResticBackupNotSucceeding cannot fire.";
                };
              }
              {
                alert = "ResticRepoNoNewSnapshots";
                # Repo-side cross-check on the REST servers: snapshot blobs
                # written per repo and server, since the servers share repo
                # names and one must not hide the other. Counter resets on
                # restart, hence increase() guarded by the exporter being up;
                # secondary to the client push above.
                expr = ''sum by (repo, host, target) (increase(rest_server_blob_write_bytes_total{type="snapshots"}[26h])) == 0 and on (host) up{job="restic-server"} == 1'';
                for = "1h";
                labels.severity = "warning";
                annotations = {
                  summary = "No new snapshots written to repo {{ $labels.repo }} on {{ $labels.host }} in 26h";
                  description = "No client has completed a backup into this repository for over a day.";
                };
              }
              {
                alert = "ResticMaintenanceStale";
                # ServiceFailed only sees a run that failed. The offset arm keeps
                # a new host quiet for one period, yet catches a timer that has
                # never fired (0). `for` outlasts the timers' random delay, which
                # also applies to the catch-up run after a long shutdown.
                expr = ''
                  time() - systemd_timer_last_trigger_seconds{name=~"restic-(check|prune)-.+\\.timer",name!="restic-check-jotta.timer"} > 8 * 86400
                  and systemd_timer_last_trigger_seconds offset 8d
                  or
                  time() - systemd_timer_last_trigger_seconds{name="restic-check-jotta.timer"} > 32 * 86400
                  and systemd_timer_last_trigger_seconds offset 32d
                '';
                for = "12h";
                labels.severity = "warning";
                annotations = {
                  summary = "{{ $labels.name }} on {{ $labels.host }} has stopped firing";
                  description = "The timer missed its schedule (weekly, or monthly for the Jotta check), so the repository is no longer checked or pruned.";
                };
              }
              {
                alert = "SystemdTimerMetricsMissing";
                # Canary for every rule that ages systemd_timer_last_trigger_seconds.
                expr = ''up{job="systemd"} == 1 unless on (instance) systemd_timer_last_trigger_seconds'';
                for = "30m";
                labels.severity = "warning";
                annotations = {
                  summary = "Systemd exporter on {{ $labels.host }} is up but systemd_timer_last_trigger_seconds is absent";
                  description = "The backup timer staleness alerts cannot fire for this host. Check the exporter for a renamed metric or a changed collector.";
                };
              }
              {
                alert = "StalwartRestoreTestStale";
                # A run that fails also trips ServiceFailed. One that is skipped
                # or never started shows only here.
                expr = ''
                  time() - stalwart_restore_test_last_success_seconds{repo!="jotta"} > 8 * 86400
                  or
                  time() - stalwart_restore_test_last_success_seconds{repo="jotta"} > 32 * 86400
                '';
                for = "1h";
                labels.severity = "warning";
                annotations = {
                  summary = "The mail backup on {{ $labels.repo }} has not passed its restore test in time";
                  description = "Expected weekly, monthly for jotta. Run stalwart-restore-test-{{ $labels.repo }}.service on {{ $labels.host }} and check its log.";
                };
              }
              {
                alert = "StalwartRestoreTestMissing";
                # Per site, so one that passes cannot hide one that never did.
                # The labels let a dead host inhibit it.
                expr = lib.concatMapStringsSep " or " (
                  repo:
                  ''absent(stalwart_restore_test_last_success_seconds{host="mail-giga",target="mail-giga",repo="${repo}"})''
                ) (lib.attrNames inputs.self.nixosConfigurations.mail-giga.config.services.restic.jobs);
                for = "1d";
                labels.severity = "warning";
                annotations = {
                  summary = "The mail backup on {{ $labels.repo }} has no passed restore test on record";
                  description = "StalwartRestoreTestStale cannot fire for this site. Run stalwart-restore-test-{{ $labels.repo }}.service on {{ $labels.host }} and check its log.";
                };
              }
              {
                alert = "StalwartRestoreTestNoSpace";
                expr = "stalwart_restore_test_space_short == 1";
                labels.severity = "warning";
                annotations = {
                  summary = "The restore test of {{ $labels.repo }} on {{ $labels.host }} found too little free space";
                  description = "It needs room for twice the mail store and a fifth of the pool free after that. Nothing was restored.";
                };
              }
              # Jotta proxy (rclone serve restic on core.tjoda). Not probed on its VIP:
              # that port deletes backups, so this host has no grant for it.
              {
                alert = "ResticJottaProxyNoTraffic";
                # Repo-side cross-check, the rest_server_blob_write equivalent
                # for the proxy: rclone only has core transfer stats, but
                # hourly client backups mean bytes must flow daily. Counter
                # resets on restart, hence increase() guarded by up.
                expr = ''sum(increase(rclone_bytes_transferred_total{job="rclone-jotta"}[26h])) == 0 and on () up{job="rclone-jotta"} == 1'';
                for = "1h";
                labels.severity = "warning";
                annotations = {
                  summary = "No bytes moved through the Jotta restic proxy in 26h";
                  description = "The proxy is up but no client backup has pushed data through it for over a day; check the client jotta jobs and the token-check unit on core.tjoda.";
                };
              }
              {
                alert = "ResticJottaProxyMetricsMissing";
                # Metric-rename canary: without it a renamed series turns the
                # no-traffic cross-check silently green.
                expr = ''absent(rclone_bytes_transferred_total) and on () up{job="rclone-jotta"} == 1'';
                for = "15m";
                labels.severity = "warning";
                annotations = {
                  summary = "Jotta proxy scrape is up but rclone_bytes_transferred_total is absent";
                  description = "The rclone metric names have changed (version bump?); ResticJottaProxyNoTraffic is blind until the rules are updated.";
                };
              }
              # tsrestic on storage.giga; ExporterDown has the scrape itself.
              {
                alert = "TsresticProbeDown";
                expr = ''probe_success{job="tsrestic-probe"} == 0'';
                for = "15m";
                labels.severity = "warning";
                annotations = {
                  summary = "tsrestic does not serve its test repository from Jottacloud";
                  description = "The server on {{ $labels.target }} is down, its Jotta login is dead, or the grant changed. journalctl -u tsrestic there has the cause; machines/storage.giga/README.md has the new login.";
                };
              }
              {
                alert = "TsresticStoreErrors";
                # The probe only reads, so it misses failing uploads. The limit
                # is above what the probe alone adds while it fails.
                expr = ''sum by (host, target, reason) (increase(tsrestic_rejects_total{reason=~"storage|cut_short"}[1h])) > 40'';
                labels.severity = "warning";
                annotations = {
                  summary = "Jottacloud keeps failing requests to {{ $labels.host }} ({{ $labels.reason }})";
                  description = "Clients retry for a while, then their backup fails. journalctl -u tsrestic on {{ $labels.target }} has Jotta's answer.";
                };
              }
              {
                alert = "TsresticRefusals";
                # restic tries to delete a file after a failed upload, so a few
                # of reason="rule" are normal.
                expr = ''
                  sum by (host, target, reason) (increase(tsrestic_rejects_total{reason=~"cap|damaged"}[1h])) > 0
                  or sum by (host, target, reason) (increase(tsrestic_rejects_total{reason="rule"}[1h])) > 20
                '';
                labels.severity = "warning";
                annotations = {
                  summary = "{{ $labels.host }} refuses requests ({{ $labels.reason }})";
                  description = "cap: a client asks for a repository it has no grant for. rule: a client tries to delete or overwrite. damaged: a stored object does not match its name. journalctl -u tsrestic on {{ $labels.target }} names the client.";
                };
              }
              {
                alert = "TsresticPruneFailed";
                # A restart of the server forgets the series, hence the range.
                expr = "last_over_time(tsrestic_prune_success[14d]) == 0";
                labels.severity = "warning";
                annotations = {
                  summary = "The last prune of {{ $labels.store }}/{{ $labels.repo }} on {{ $labels.host }} failed";
                  description = "It stops before it deletes anything it is not sure of. The client's log and journalctl -u tsrestic on {{ $labels.target }} name the step.";
                };
              }
              {
                alert = "TsresticMetricsMissing";
                # Every series of the rejects exists from the start.
                expr = ''up{job="tsrestic"} == 1 unless on (instance) tsrestic_rejects_total'';
                for = "15m";
                labels.severity = "warning";
                annotations = {
                  summary = "tsrestic scrape of {{ $labels.host }} is up but tsrestic_rejects_total is absent";
                  description = "The metric names have changed; TsresticStoreErrors and TsresticRefusals are blind until the rules are updated.";
                };
              }
              # tsjit on ts1p.giga; ExporterDown has the scrape itself.
              {
                alert = "TsjitFailing";
                expr = ''
                  label_replace(sum by (host, target) (increase(tsjit_notify_errors_total[1h])), "kind", "notify", "", "") > 0
                  or label_replace(sum by (host, target) (increase(tsjit_tailscale_errors_total[1h])), "kind", "tailscale", "", "") > 0
                '';
                labels.severity = "warning";
                annotations = {
                  summary = "tsjit fails on {{ $labels.target }} ({{ $labels.kind }})";
                  description = "notify: Discord did not take a request, so nobody heard of it. tailscale: access did not open, close or show, so check the page for access that is still open. journalctl -u tsjit there has the cause.";
                };
              }
              {
                alert = "TsjitMetricsMissing";
                # Both counters exist from the start.
                expr = ''up{job="tsjit"} == 1 unless on (instance) (tsjit_notify_errors_total and on (instance) tsjit_tailscale_errors_total)'';
                for = "15m";
                labels.severity = "warning";
                annotations = {
                  summary = "tsjit scrape is up but an error metric is absent";
                  description = "The metric names have changed; TsjitFailing is blind until the rule is updated.";
                };
              }
              # Gradient on gigabuilder. ExporterDown has the server and its
              # database: its /metrics fails without one.
              {
                alert = "GradientWorkerMissing";
                expr = "gradient_workers_connected == 0";
                for = "10m";
                labels.severity = "warning";
                annotations = {
                  summary = "Gradient has no worker";
                  description = "Nothing evaluates or builds. Check gradient-worker on {{ $labels.target }}, and that worker.id and the worker_id in the state still match.";
                };
              }
              {
                alert = "GradientEvaluationStuck";
                expr = "gradient_open_evaluation_idle_seconds > 4 * 3600";
                labels.severity = "warning";
                annotations = {
                  summary = "A Gradient evaluation has not moved for {{ $value | humanizeDuration }}";
                  description = "It waits for a worker or for cache space, or the server hangs. Its page has the reason. Abort it and start it again if there is none.";
                };
              }
              {
                alert = "GradientCacheNearLimit";
                expr = "max(gradient_cache_nar_bytes) / max(gradient_cache_limit_bytes) > 0.8";
                for = "30m";
                labels.severity = "warning";
                annotations = {
                  summary = "Gradient's cache is at {{ $value | humanizePercentage }} of its limit";
                  description = "At the limit new evaluations wait and running builds fail at upload. Nothing is evicted. Lower keep_evaluations or raise the limit in machines/gigabuilder/gradient.nix.";
                };
              }
              {
                alert = "GradientClosureOverBudget";
                expr = "gradient_closure_bytes > gradient_closure_budget_bytes";
                for = "30m";
                labels.severity = "warning";
                annotations = {
                  summary = "Gradient's roots hold {{ $value | humanize1024 }}B of the store on {{ $labels.host }}";
                  description = "tsnixcache can not collect these paths and evicts those of the fleet first. Lower keep_evaluations in machines/gigabuilder/gradient.nix.";
                };
              }
              {
                alert = "GradientNarsBlocked";
                expr = "gradient_nars_blocked > 0";
                labels.severity = "warning";
                annotations = {
                  summary = "{{ $value }} Gradient import(s) into the store on {{ $labels.host }} are blocked";
                  description = "The store already has the path with other content. The Storage tab of the administration page has the error. Remove the other variant with nix-store --delete.";
                };
              }
              {
                alert = "GradientExecJobFailed";
                expr = "gradient_exec_jobs_failed_last_hour > 0";
                labels.severity = "warning";
                annotations = {
                  summary = "{{ $value }} Gradient deploy job(s) failed in the last hour";
                  description = "deployd did not get its poke, or the job was aborted after it. The check on GitHub can be green all the same. A person runs the job again in Gradient.";
                };
              }
              {
                alert = "GradientMetricsMissing";
                # A renamed metric, or a collector that stopped, must not turn
                # the alerts above off.
                expr = ''
                  up{job="gradient"} == 1 unless on (instance) (gradient_workers_connected and on (instance) gradient_cache_nar_bytes)
                  or up{job="gradient"} == 1 unless on (target) (time() - gradient_textfile_collected_seconds < 3600)
                '';
                for = "30m";
                labels.severity = "warning";
                annotations = {
                  summary = "Gradient is up but some of its metrics are absent or old";
                  description = "The Gradient alerts are blind. Check gradient-textfile-metrics.service on {{ $labels.target }}, and the metric names after a re-pin.";
                };
              }
              {
                alert = "PostgresqlBackupStale";
                # See ResticBackupStale for the `> 0` guard. This one bit
                # hardest: pg_dump is nightly, so a reboot false-paged
                # critical for hours rather than until the next hourly tick.
                expr = ''
                  time() - systemd_timer_last_trigger_seconds{name=~"postgresqlBackup-.*\\.timer"} > 26 * 3600
                  and systemd_timer_last_trigger_seconds{name=~"postgresqlBackup-.*\\.timer"} > 0
                '';
                for = "30m";
                labels.severity = "critical";
                annotations = {
                  summary = "postgres dump {{ $labels.name }} stale on {{ $labels.host }}";
                  description = "The nightly pg_dump timer has not fired for over a day; the restic snapshots are carrying a stale dump.";
                };
              }
              {
                alert = "RusticBackupStale";
                # macOS laptops (krair/kratail2) back up irreplaceable data
                # (iMessage, Signal, Keychains) via rustic; the watchdog pushes
                # the newest-snapshot timestamp to the pushgateway. This is the
                # consumer: a laptop online but silently not backing up ages the
                # timestamp even while push_time stays fresh. 3 days tolerates
                # travel; the pushed value persists in the pushgateway so an
                # offline laptop still trips this rather than PushgatewayGroupStale.
                expr = "time() - rustic_backup_last_snapshot_timestamp_seconds > 3 * 86400";
                for = "30m";
                labels.severity = "warning";
                annotations = {
                  summary = "rustic backup on {{ $labels.host }} is stale (>3d)";
                  description = "No fresh rustic snapshot for over three days; the laptop's backups have silently stopped.";
                };
              }
              {
                alert = "RusticBackupMetricsMissing";
                # A healthy peer must not mask a laptop that has never pushed,
                # or whose persisted series was removed from the pushgateway.
                expr = lib.concatMapStringsSep " or " (
                  host: ''absent(rustic_backup_last_snapshot_timestamp_seconds{host="${host}"})''
                ) rusticHosts;
                for = "6h";
                labels.severity = "warning";
                annotations = {
                  summary = "No rustic backup timestamp for {{ $labels.host }}";
                  description = "rustic_backup_last_snapshot_timestamp_seconds is absent for this configured laptop; its backup dead-man is blind.";
                };
              }
              {
                alert = "SfiberProxyDown";
                # sfiber-check on core.tjoda pushes sfiber_proxy_up{proxy}=0 for a
                # tailscale-proxy that is not Running (expired key / dead foreign
                # headscale). The 0 is the whole signal — a down-but-still-pushing
                # proxy never trips PushgatewayGroupStale.
                expr = "sfiber_proxy_up == 0";
                for = "30m";
                labels.severity = "warning";
                annotations = {
                  summary = "sfiber proxy {{ $labels.proxy }} is down";
                  description = "A remote-client backup-ingest tailscale proxy is not Running; remote backups into it fail silently.";
                };
              }
              {
                alert = "NginxLogParseErrors";
                # The only signal that a log-format change silently zeroed the
                # nginxlog counters — which would make the nginx availability SLO
                # read 100% healthy against no data.
                expr = "rate(nginxlog_parse_errors_total[10m]) > 0";
                for = "10m";
                labels.severity = "warning";
                annotations = {
                  summary = "nginxlog exporter failing to parse the access log on {{ $labels.host }}";
                  description = "Parse errors mean the log format drifted; nginxlog_http_response_count_total is silently undercounting and the nginx SLO is blind.";
                };
              }
              {
                alert = "Ts1pOpAuthFailed";
                # A revoked/expired 1Password service-account credential —
                # otherwise hidden behind the 24h secret cache until it drains.
                # ts1p_op_auth_failed_total is a varz counter (source-verified);
                # requires the ts1p /metrics fork + tcp:443 ACL to setec.
                expr = "increase(ts1p_op_auth_failed_total[30m]) > 0";
                for = "5m";
                labels.severity = "critical";
                annotations = {
                  summary = "1Password authentication is failing on {{ $labels.host }}";
                  description = "This setec instance cannot authenticate to 1Password; secret warms will fail once the cache drains.";
                };
              }
            ];
          }

          # Headscale — the tailnet control plane. Alerts use the native
          # headscale_nodestore_* gauges (hscontrol/state/node_store.go) and
          # the standard process_*/go_* collectors. We deliberately do NOT
          # touch go-chi's http_requests_total — it is OPTIONS-only upstream
          # (Skip bug) and adds nothing over these.
          {
            name = "headscale";
            rules = [
              {
                alert = "HeadscaleNodestoreEmpty";
                # The fingerprint of a bad restore / wiped sqlite: process up,
                # zero nodes. Live instances only (headscaleGigaLive).
                expr = ''headscale_nodestore_nodes{live="true"} == 0'';
                for = "15m";
                labels.severity = "critical";
                annotations = {
                  summary = "Headscale {{ $labels.headscale }} on {{ $labels.host }} reports zero nodes";
                  description = "The node table is empty while headscale runs — wiped or corrupt database, or a bad litestream restore.";
                };
              }
              {
                alert = "HeadscaleMetricsMissing";
                # Without the gauge HeadscaleNodestoreEmpty has nothing to
                # compare: a rename or a broken registry must page.
                expr = ''up{job="headscale",live="true"} == 1 unless on (job, instance) headscale_nodestore_nodes{job="headscale"}'';
                for = "15m";
                labels.severity = "critical";
                annotations = {
                  summary = "Headscale {{ $labels.headscale }} on {{ $labels.host }} is up but headscale_nodestore_nodes is absent";
                  description = "This live instance's node gauge disappeared (metric rename or broken registry); HeadscaleNodestoreEmpty is blind for it.";
                };
              }
              {
                alert = "HeadscaleQueueBacklog";
                # sqlite write-contention proxy.
                expr = "headscale_nodestore_queue_depth > 10";
                for = "10m";
                labels.severity = "warning";
                annotations = {
                  summary = "Headscale {{ $labels.headscale }} on {{ $labels.host }} nodestore queue depth {{ $value }}";
                  description = "Write operations are queueing — sqlite contention or an overloaded event loop.";
                };
              }
              {
                alert = "HeadscaleResourceExhaustion";
                # fd ratio is the earliest overload signal: every long-poll
                # holds a descriptor. CPU/goroutine bounds tuned vs. an idle
                # baseline of a small homelab tailnet.
                expr = ''
                  process_open_fds{job="headscale"} / process_max_fds{job="headscale"} > 0.8
                                    or rate(process_cpu_seconds_total{job="headscale"}[5m]) > 0.8
                                    or go_goroutines{job="headscale"} > 1000
                                    or process_resident_memory_bytes{job="headscale"} > 1e9
                '';
                for = "15m";
                labels.severity = "warning";
                annotations = {
                  summary = "Headscale {{ $labels.headscale }} resource pressure on {{ $labels.host }}";
                  description = "File descriptors, CPU, goroutines, or RSS are far above baseline — headscale is overloaded or leaking.";
                };
              }
            ];
          }

          # Saturation / oversubscription — the "everything is slow but
          # nothing is down" tier for the small shared Oracle VMs. PSI is the
          # load-bearing signal; steal stays ~0 on A1 Flex (dedicated OCPUs),
          # so no steal alert.
          {
            name = "saturation";
            rules = [
              {
                alert = "CPUPressure";
                expr = "rate(node_pressure_cpu_waiting_seconds_total[10m]) > 0.25";
                for = "30m";
                labels.severity = "warning";
                annotations = {
                  summary = "{{ $labels.host }}: tasks waiting for CPU {{ $value | humanizePercentage }} of the time";
                  description = "Sustained CPU pressure — the box is oversubscribed for its workload.";
                };
              }
              {
                alert = "MemoryPressure";
                expr = "rate(node_pressure_memory_stalled_seconds_total[10m]) > 0.05";
                for = "15m";
                labels.severity = "critical";
                annotations = {
                  summary = "{{ $labels.host }}: actively thrashing on memory";
                  description = "Tasks are fully stalled on memory reclaim; the host is effectively unusable until pressure drops.";
                };
              }
              {
                alert = "SwapThrash";
                expr = ''
                  rate(node_vmstat_pswpout[10m]) > 1000
                                    and (node_memory_SwapTotal_bytes - node_memory_SwapFree_bytes) / node_memory_SwapTotal_bytes > 0.8
                '';
                for = "15m";
                labels.severity = "warning";
                annotations = {
                  summary = "{{ $labels.host }}: swapping heavily with swap nearly full";
                  description = "zram/swap is thrashing — memory is oversubscribed. Mere swap usage never alerts; sustained swap-out does.";
                };
              }
              {
                alert = "ConntrackNearLimit";
                # Ratio self-selects the NAT gateways; other hosts idle far
                # below the limit.
                expr = "node_nf_conntrack_entries / node_nf_conntrack_entries_limit > 0.8";
                for = "10m";
                labels.severity = "warning";
                annotations = {
                  summary = "{{ $labels.host }}: conntrack table {{ $value | humanizePercentage }} full";
                  description = "The NAT gateway is about to start dropping new connections.";
                };
              }
              {
                alert = "FileDescriptorsNearLimit";
                expr = "node_filefd_allocated / node_filefd_maximum > 0.8";
                for = "10m";
                labels.severity = "warning";
                annotations = {
                  summary = "{{ $labels.host }}: system file descriptors {{ $value | humanizePercentage }} of max";
                  description = "Something is leaking fds; services will start failing to open sockets/files.";
                };
              }
              {
                alert = "HttpsProbeSlow";
                # The 1–5s degraded band: the probe module times out at 5s
                # (down), but sustained slowness is the earliest user-visible
                # oversubscription signal.
                expr = ''probe_duration_seconds{job="https-probes"} > 2'';
                for = "15m";
                labels.severity = "warning";
                annotations = {
                  summary = "{{ $labels.instance }} responding slowly ({{ $value }}s)";
                  description = "The endpoint answers but takes >2s — degraded, likely host saturation or upstream trouble.";
                };
              }
            ];
          }

          # Monitoring-of-the-monitoring. The Watchdog fires always; a
          # dedicated Alertmanager route forwards it to healthchecks.io, which
          # pages out-of-band when the pings stop. Everything else here would
          # otherwise fail silently into the same Discord webhook it reports on.
          {
            name = "monitoring";
            rules = [
              {
                alert = "Watchdog";
                expr = "vector(1)";
                labels.severity = "heartbeat";
                annotations = {
                  summary = "Dead-man heartbeat";
                  description = "Always firing. If healthchecks.io stops receiving this, Prometheus, Alertmanager, or the delivery path is down.";
                };
              }
              {
                alert = "PrometheusRuleEvalFailures";
                expr = "increase(prometheus_rule_evaluation_failures_total[15m]) > 0";
                for = "5m";
                labels.severity = "critical";
                annotations = {
                  summary = "Prometheus rule evaluation is failing";
                  description = "{{ $value }} rule evaluation failures in 15m — some alerts are not being evaluated at all.";
                };
              }
              {
                alert = "PrometheusNotificationErrors";
                expr = "increase(prometheus_notifications_errors_total[15m]) > 0";
                for = "5m";
                labels.severity = "critical";
                annotations = {
                  summary = "Prometheus cannot deliver alerts to Alertmanager";
                  description = "Errors on the Prometheus → Alertmanager leg; firing alerts may not be reaching any receiver.";
                };
              }
              {
                alert = "PrometheusTSDBErrors";
                expr = "increase(prometheus_tsdb_compactions_failed_total[4h]) > 0 or increase(prometheus_tsdb_wal_corruptions_total[4h]) > 0";
                labels.severity = "critical";
                annotations = {
                  summary = "Prometheus TSDB compaction/WAL errors on {{ $labels.instance }}";
                  description = "The metrics store itself is unhealthy; history and alerting are at risk.";
                };
              }
              {
                alert = "AlertmanagerConfigReloadFailed";
                expr = "alertmanager_config_last_reload_successful == 0";
                for = "10m";
                labels.severity = "critical";
                annotations = {
                  summary = "Alertmanager is running a stale configuration";
                  description = "The last Alertmanager config reload failed; routing/receiver changes are not in effect.";
                };
              }
            ];
          }

          # Incus hypervisor and VM alerts
          {
            name = "incus";
            rules = incusMissingRules ++ [
              # Daemon health
              {
                alert = "IncusDaemonDown";
                expr = ''up{job="incus"} == 0'';
                for = "5m";
                labels.severity = "critical";
                annotations = {
                  summary = "Incus daemon unreachable on {{ $labels.instance }}";
                  description = "The Incus metrics endpoint on {{ $labels.instance }} has been down for more than 5 minutes. All VMs on this hypervisor may be affected.";
                };
              }
              {
                alert = "IncusDaemonWarnings";
                # Fire on NEW warnings, not on the standing count: an unacked
                # warning persists in incus's table until `incus warning delete`,
                # so `> 0` pins this on forever and re-notifies every 12h. delta
                # over 30m trips when the count rises and clears once it stops,
                # so a one-off warning pages once instead of nagging.
                expr = "delta(incus_warnings_total[30m]) > 0";
                for = "10m";
                labels.severity = "warning";
                annotations = {
                  summary = "New Incus warning(s) on {{ $labels.instance }}";
                  description = "The Incus daemon on {{ $labels.instance }} raised a new warning. Check 'incus warning list' (clear stale ones with 'incus warning delete').";
                };
              }
              {
                alert = "IncusDaemonRestarted";
                expr = "incus_uptime_seconds < 300";
                labels.severity = "warning";
                annotations = {
                  summary = "Incus daemon recently restarted on {{ $labels.instance }}";
                  description = "The Incus daemon on {{ $labels.instance }} has been running for less than 5 minutes (uptime: {{ $value }}s).";
                };
              }

              {
                alert = "TsnixcacheDiskFull";
                # tsnixcache is the ONLY GC on gigabuilder's nix store (fleet
                # GC is force-disabled); if GC wedges, the build host fills up.
                expr = "tsnixcache_gc_disk_used_pct > 97";
                for = "1h";
                labels.severity = "critical";
                annotations = {
                  summary = "tsnixcache store disk {{ $value }}% full";
                  description = "GC is not keeping up (or is broken) on gigabuilder; builds will start failing when the store fills.";
                };
              }
              {
                alert = "TsnixcacheGCErrors";
                expr = "increase(tsnixcache_gc_errors_total[1h]) > 0";
                labels.severity = "warning";
                annotations = {
                  summary = "tsnixcache GC reporting errors";
                  description = "Garbage collection on the fleet nix cache is failing; disk-full follows if this persists.";
                };
              }
              {
                alert = "IncusInstanceOOMKill";
                expr = "increase(incus_memory_OOM_kills_total[5m]) > 0";
                for = "1m";
                labels.severity = "critical";
                annotations = {
                  summary = "OOM kill in Incus VM {{ $labels.name }}";
                  description = "An OOM kill was detected inside the Incus VM {{ $labels.name }} ({{ $labels.type }}).";
                };
              }
              {
                alert = "IncusInstanceMemoryPressure";
                expr = "(incus_memory_MemAvailable_bytes / incus_memory_MemTotal_bytes) < 0.10";
                for = "5m";
                labels.severity = "warning";
                annotations = {
                  summary = "Incus VM {{ $labels.name }} has less than 10% memory available";
                  description = "The Incus VM {{ $labels.name }} has {{ $value | humanizePercentage }} memory available. Consider increasing its memory allocation.";
                };
              }
              {
                alert = "IncusInstanceSwapHigh";
                expr = "incus_memory_Swap_bytes > 1e9";
                for = "15m";
                labels.severity = "warning";
                annotations = {
                  summary = "Incus VM {{ $labels.name }} using {{ $value | humanize1024 }}B swap";
                  description = "The Incus VM {{ $labels.name }} is using more than 1GB of swap for over 15 minutes. This may indicate memory pressure.";
                };
              }
              {
                alert = "IncusInstanceNetworkErrors";
                expr = ''rate(incus_network_receive_errs_total{device!="lo"}[5m]) + rate(incus_network_transmit_errs_total{device!="lo"}[5m]) > 0'';
                for = "5m";
                labels.severity = "warning";
                annotations = {
                  summary = "Network errors on {{ $labels.device }} in Incus VM {{ $labels.name }}";
                  description = "The network interface {{ $labels.device }} in Incus VM {{ $labels.name }} has been experiencing errors.";
                };
              }

              # Hypervisor host alerts. IncusOS passes node_* series through
              # its /1.0/metrics endpoint (live-verified 2026-07: 4483 node_*
              # series incl. fstype="ext4",mountpoint="/"). Only the default
              # node_exporter collectors come through (cpu/meminfo/filesystem/
              # diskstats/loadavg/hwmon/netdev/nvme) — the systemd collector is
              # NOT among them, so there is no node_systemd_unit_state to alert
              # a failed hypervisor unit on. Newer IncusOS releases write
              # smartmon_* into node_exporter's textfile dir, and the zfs
              # collector reports pool state, so disks and pools are covered.
              # incusos_* (pending reboot, release) lives only at /os/1.0/metrics,
              # which needs an IncusOS admin client cert, so it is not scraped.
              {
                alert = "IncusOSPoolUnhealthy";
                # The collector exports every state with 1 on the current one.
                expr = ''node_zfs_zpool_state{role="incus",state!="online"} == 1'';
                for = "5m";
                labels.severity = "critical";
                annotations = {
                  summary = "ZFS pool {{ $labels.zpool }} is {{ $labels.state }} on {{ $labels.host }}";
                  description = "An IncusOS storage pool left the online state. Check incus admin os system storage show {{ $labels.host }}:";
                };
              }
              {
                alert = "IncusOSDiskUnhealthy";
                # No absent() canary yet: the IncusOS stable channel does not
                # ship smartmon_* everywhere, so one would fire forever. Add it
                # once every IncusOS host reports smartmon_device_info.
                # IncusOS writes healthy 0 when SMART is disabled and there is
                # no assessment, so only trust it where SMART is enabled.
                expr = ''smartmon_device_smart_healthy{role="incus"} == 0 and on (host, disk) smartmon_device_smart_enabled == 1'';
                for = "5m";
                labels.severity = "critical";
                annotations = {
                  summary = "SMART reports disk {{ $labels.disk }} unhealthy on {{ $labels.host }}";
                  description = "The drive's SMART self-assessment failed. Check incus admin os system storage show {{ $labels.host }}: and plan the replacement.";
                };
              }
              {
                alert = "IncusOSSmartStale";
                # IncusOS rewrites smartmon.prom every 15m. If the writer stops,
                # the last readings stay and IncusOSDiskUnhealthy goes blind.
                expr = ''time() - node_textfile_mtime_seconds{role="incus",file=~".*/smartmon.prom"} > 3600'';
                for = "15m";
                labels.severity = "warning";
                annotations = {
                  summary = "IncusOS SMART readings on {{ $labels.host }} are over an hour old";
                  description = "smartmon.prom has not been rewritten, so disk health alerts see stale data. Check incus admin os debug log {{ $labels.host }}: for the smart_metrics job.";
                };
              }
              {
                alert = "HypervisorLowMem";
                # Hypervisors run tight by design and idle near 5% available
                # with no memory stall; only near-exhaustion is worth a page.
                # Real harm is MemoryPressure's job (PSI).
                expr = ''(node_memory_MemAvailable_bytes{role="incus"} / node_memory_MemTotal_bytes{role="incus"}) * 100 < 2'';
                for = "30m";
                labels.severity = "critical";
                annotations = {
                  summary = "Hypervisor {{ $labels.instance }}: {{ $value }}% memory available";
                  description = "The Incus hypervisor has under 2% memory available. All VMs on this host may be affected.";
                };
              }
              {
                alert = "HypervisorLowDisk";
                expr = ''node_filesystem_avail_bytes{role="incus",fstype="ext4",mountpoint="/"} / 1024 / 1024 < 2048'';
                for = "5m";
                labels.severity = "critical";
                annotations = {
                  summary = "Hypervisor {{ $labels.instance }}: {{ $value }}MB free on root filesystem";
                  description = "The Incus hypervisor root filesystem has less than 2GB free. This can prevent VM operations and daemon functionality.";
                };
              }
              {
                alert = "HypervisorHighCPU";
                expr = ''node_load15{role="incus"} > count without (cpu, mode) (node_cpu_seconds_total{role="incus",mode="idle"})'';
                for = "15m";
                labels.severity = "warning";
                annotations = {
                  summary = "Hypervisor {{ $labels.instance }}: 15m load average {{ $value }} exceeds CPU count";
                  description = "The Incus hypervisor load average has exceeded its CPU count for more than 15 minutes. VM performance may be degraded.";
                };
              }
            ];
          }
        ];
      })
    ];

    exporters.blackbox = {
      enable = true;
      listenAddress = "127.0.0.1";
      configFile = blackboxConfigFile;
    };

    alertmanager = {
      enable = true;

      listenAddress = "0.0.0.0";

      webExternalUrl = "http://alertmanager/";

      # environmentFile interpolation is done after the check config
      # is done, which means it will fail with a missing discord webhook.
      checkConfig = false;
      environmentFile = config.age.secrets.alertmanager-env.path;

      configuration = {
        route = {
          # Group by the dependency target so a same-name fan-out (e.g. six
          # ResticBackupNotSucceeding, or every ExporterDown on a host) arrives
          # as one notification. Alerts without `target` group by alertname only.
          group_by = [
            "alertname"
            "target"
          ];
          group_wait = "30s";
          group_interval = "5m";
          repeat_interval = "4h";
          receiver = "discord";
          routes = [
            {
              # Dead-man heartbeat: continuously re-notified to healthchecks.io,
              # never to Discord. Silence on this route is what pages.
              match = {
                severity = "heartbeat";
              };
              receiver = "deadman";
              group_wait = "10s";
              group_interval = "1m";
              repeat_interval = "4m";
            }
            {
              match = {
                severity = "critical";
              };
              receiver = "critical";
              group_wait = "10s";
              group_interval = "1m";
              repeat_interval = "1h";
            }
            {
              match = {
                severity = "warning";
              };
              receiver = "discord";
              group_wait = "2m";
              group_interval = "10m";
              repeat_interval = "12h";
            }
          ];
        };

        # Inhibits key on the normalized `target` label (the host whose failure
        # an alert reflects — see targetRelabel/vipBacking/resticTargetRelabels
        # above). NodeExporterDown always carries target=<its host>, so a target
        # that lacks the label is never matched and still pages (footgun-safe).
        inhibit_rules = [
          {
            # A dead host suppresses every alert that depends on it — its own
            # exporters/services AND cross-host dependents (that host's VIP
            # probes, the backups targeting it, litestream→garage, …). One page.
            source_matchers = [ "alertname=\"NodeExporterDown\"" ];
            target_matchers = [ "alertname!=\"NodeExporterDown\"" ];
            equal = [ "target" ];
          }
          {
            # A hypervisor outage takes every guest VM down at once. IncusDaemonDown
            # is the only signal for core-ldn (no node exporter of its own), and it
            # carries hypervisor=<self>; guest alerts carry hypervisor=<backing
            # host>, so this collapses the ~20-alert guest storm to one page. The
            # hypervisors' own node alerts lack the label and still page.
            source_matchers = [ "alertname=\"IncusDaemonDown\"" ];
            target_matchers = [ "alertname!=\"IncusDaemonDown\"" ];
            equal = [ "hypervisor" ];
          }
          {
            # If an exporter is down, suppress downstream alerts from that host.
            # IncusDaemonDown fires on the same up series and inhibits this
            # ExporterDown by hypervisor; inhibiting it back would mute both.
            source_matchers = [ "alertname=\"ExporterDown\"" ];
            target_matchers = [ "alertname!~\"ExporterDown|NodeExporterDown|IncusDaemonDown\"" ];
            # headscale: one host and job scrape several servers, and one
            # down must not mute its siblings. Absent on both sides elsewhere.
            equal = [
              "host"
              "job"
              "headscale"
            ];
          }
          {
            # Critical inhibits warning for the same alert, host and integration.
            # Alerts without integration still match each other.
            source_matchers = [ "severity=\"critical\"" ];
            target_matchers = [ "severity=\"warning\"" ];
            equal = [
              "alertname"
              "host"
              "integration"
            ];
          }
          {
            # A scrape-SLO burn is redundant with the exporter/node being down
            # that caused it — page on the symptom, not the burn. Sloth burn
            # alerts carry `job` (not host/target), so match on job.
            source_matchers = [ ''alertname=~"ExporterDown|NodeExporterDown"'' ];
            target_matchers = [ ''alertname="ScrapeErrorBudgetBurn"'' ];
            equal = [ "job" ];
          }
          {
            # Same for probe-SLO burn: suppress it while the probe it measures is
            # already firing down. Both carry the probe URL as `instance`.
            source_matchers = [ ''alertname=~"TailnetServiceDown|HttpsProbeDown"'' ];
            target_matchers = [ ''alertname=~"TailnetProbeErrorBudgetBurn|PublicProbeErrorBudgetBurn"'' ];
            equal = [ "instance" ];
          }
        ];

        receivers = [
          {
            name = "discord";
            discord_configs = [
              {
                webhook_url = "$DISCORD_WEBHOOK_URL";
              }
            ];
          }
          {
            # Critical fans out to Discord AND email so a dead webhook alone
            # can't hide a page. Email relays through gigabuilder (smtp.fap.no).
            name = "critical";
            discord_configs = [
              {
                webhook_url = "$DISCORD_WEBHOOK_URL";
              }
            ];
            email_configs = [
              {
                to = "kristoffer@dalby.cc";
                from = "alertmanager@oracldn.fap.no";
                # core.oracldn no longer runs a local postfix (it uses send-only
                # nullmailer). Relay email through gigabuilder's SMTP relay, same
                # as the rest of the fleet.
                smarthost = "smtp.fap.no:25";
                require_tls = false;
              }
            ];
          }
          {
            # healthchecks.io ping URL; pinged on every Watchdog re-notify.
            # HEALTHCHECKS_WATCHDOG_URL must exist in secrets/alertmanager-env.age.
            name = "deadman";
            webhook_configs = [
              {
                url = "$HEALTHCHECKS_WATCHDOG_URL";
                send_resolved = false;
              }
            ];
          }
        ];
      };
    };

    pushgateway = {
      enable = true;

      web = {
        external-url = "https://pushgateway.oracldn.fap.no";
        listen-address = "localhost:9091";
      };

      persistMetrics = true;
    };
  };

  # The NixOS module sets an empty CapabilityBoundingSet which blocks the
  # AmbientCapabilities=CAP_NET_RAW needed for ICMP probes.
  systemd.services.prometheus-blackbox-exporter.serviceConfig = {
    CapabilityBoundingSet = [ "CAP_NET_RAW" ];
  };
}

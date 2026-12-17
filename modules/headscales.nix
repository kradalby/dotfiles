# Several independent headscale servers on one host, each in its own NixOS
# container running the unchanged single-instance headscale module. State
# lives on the host in /var/lib/headscales/<name> (bind-mounted), so
# Litestream, restic and the `headscale-<name>` CLI run on the host.
{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
let
  cfg = config.services.headscales;
  stateRoot = "/var/lib/headscales";
  # Not in nixpkgs' ids.nix. Host and containers share it: without a user
  # namespace the bind mount shows the same numbers on both sides.
  uid = 350;
  # The shared proxy on gw.giga is the only client of the HTTP listeners.
  gw = lib.head (
    lib.splitString "/" (lib.importJSON ../machines/gw.giga/network.json).segments.internal.address4
  );
  hostAddress = icfg: "10.250.${toString icfg.id}.1";
  localAddress = icfg: "10.250.${toString icfg.id}.2";
  httpPort = icfg: 8080 + icfg.id;
  metricsPort = icfg: 9090 + icfg.id;
  # In its own 0700 directory: the state dir is group-writable for Litestream,
  # and headscale creates the socket 0770 (UMask) before it chmods it.
  socket = name: "${stateRoot}/${name}/run/headscale.socket";

  instance =
    { config, ... }:
    {
      options = {
        id = lib.mkOption {
          # 9090+10 would take node_exporter's 9100.
          type = lib.types.ints.between 1 9;
          description = "Picks the container addresses 10.250.<id>.1 (host) and .2, and host ports 8080+id (HTTP) and 9090+id (metrics).";
        };
        serverUrl = lib.mkOption {
          type = lib.types.str;
          example = "https://headscale.example.com";
        };
        baseDomain = lib.mkOption {
          type = lib.types.str;
          description = "MagicDNS base domain.";
        };
        settings = lib.mkOption {
          inherit (pkgs.formats.yaml { }) type;
          default = { };
          description = "Merged into the container's services.headscale.settings.";
        };
        secrets = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "Host files bind-mounted read-only at the same path in the container, so settings can name them as on the host.";
        };
        dnsApiKeyFile = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Gigahost API key for the base domain's zone; turns on DNS-01 certificates for nodes.";
        };
        noiseKeyFile = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "The server's noise private key (its identity to clients). Unset, headscale generates one in the state dir.";
        };
      };
      config.secrets = lib.filter (f: f != null) [
        config.dnsApiKeyFile
        config.noiseKeyFile
      ];
    };

  container = name: icfg: {
    autoStart = true;
    privateNetwork = true;
    hostAddress = hostAddress icfg;
    localAddress = localAddress icfg;
    bindMounts = {
      "/var/lib/headscale" = {
        hostPath = "${stateRoot}/${name}";
        isReadOnly = false;
      };
    }
    // lib.genAttrs icfg.secrets (path: {
      hostPath = path;
      isReadOnly = true;
    });
    config = {
      imports = [
        inputs.headscale.nixosModules.default
        ../common/resolved.nix
      ];
      # The host's headscale build, so its CLI and this server agree on the version.
      nixpkgs.pkgs = pkgs;
      system.stateVersion = config.system.stateVersion;
      # The host's resolved stub is not reachable from a private netns.
      networking.useHostResolvConf = false;
      # Second line of defence behind the host's forward filter. Metrics
      # arrive from the tailnet, masqueraded to the host's address by tailscaled.
      networking.firewall.extraCommands = ''
        iptables -w -A nixos-fw -p tcp --dport 8080 -s ${gw},${hostAddress icfg} -j nixos-fw-accept
        iptables -w -A nixos-fw -p tcp --dport 9090 -s 100.64.0.0/10,${hostAddress icfg} -j nixos-fw-accept
      '';

      users.users.headscale.uid = uid;
      users.groups.headscale.gid = uid;

      services.headscale = {
        enable = true;
        settings = lib.mkMerge [
          icfg.settings
          {
            server_url = icfg.serverUrl;
            dns.base_domain = icfg.baseDomain;
            listen_addr = "0.0.0.0:8080";
            metrics_listen_addr = "0.0.0.0:9090";
            # In the bind mount, so the host CLI reaches it.
            unix_socket = "/var/lib/headscale/run/headscale.socket";
            # The socket is unauthenticated admin and Litestream shares the group.
            unix_socket_permission = "0700";
            trusted_proxies = [ "${gw}/32" ];
            derp.server.enabled = lib.mkDefault false;
          }
          (lib.mkIf (icfg.noiseKeyFile != null) { noise.private_key_path = icfg.noiseKeyFile; })
          (lib.mkIf (icfg.dnsApiKeyFile != null) {
            dns.certificates.enabled = true;
            dns.challenge.provider = {
              name = "gigahost";
              api_key = "file:${icfg.dnsApiKeyFile}";
            };
          })
        ];
      };

      # Host Litestream (group headscale) opens the db and WAL and writes its
      # shadow dir here. setgid keeps every file group headscale whoever
      # creates it first; UMask 0007 keeps them group-writable. Without it
      # headscale cannot open a WAL Litestream created and crash-loops.
      systemd.services.headscale.serviceConfig = {
        StateDirectoryMode = lib.mkForce "2770";
        UMask = lib.mkForce "0007";
      };
    };
  };

  # An explicit config file stops the CLI searching /etc, XDG dirs and the
  # working directory, and no ambient HEADSCALE_* (a CLI address and API key
  # would win over the socket) gets through.
  cli =
    name:
    pkgs.writeShellScriptBin "headscale-${name}" ''
      unset "''${!HEADSCALE_@}"
      export HEADSCALE_CONFIG=${
        (pkgs.formats.yaml { }).generate "headscale-${name}-cli.yaml" { unix_socket = socket name; }
      } HEADSCALE_CHECK_UPDATES=false
      exec ${lib.getExe pkgs.headscale} "$@"
    '';

  # Only traffic addressed to the host itself, on the expected interface and
  # from the expected source, is DNATed; transit traffic on these ports passes.
  forward = _: icfg: ''
    iptables -w -t nat -A nixos-nat-pre -i ${config.my.lan} -s ${gw} -m addrtype --dst-type LOCAL \
      -p tcp --dport ${toString (httpPort icfg)} -j DNAT --to-destination ${localAddress icfg}:8080
    iptables -w -t nat -A nixos-nat-pre -i tailscale0 -m addrtype --dst-type LOCAL \
      -p tcp --dport ${toString (metricsPort icfg)} -j DNAT --to-destination ${localAddress icfg}:9090
  '';

  # FORWARD is open (filterForward is off) and tailscaled puts its own accepts
  # first in filter FORWARD, so the container boundary is enforced in mangle,
  # which runs before filter: new connections into a container only through
  # the DNAT rules above, and out of one only to the LAN (the internet), never
  # to the tailnet or a sibling. Replies are established and pass.
  filterChain = "headscales-fwd";
  filterStop = ''
    iptables -w -t mangle -D FORWARD -j ${filterChain} 2>/dev/null || true
    iptables -w -t mangle -F ${filterChain} 2>/dev/null || true
    iptables -w -t mangle -X ${filterChain} 2>/dev/null || true
  '';
  filterStart = ''
    iptables -w -t mangle -N ${filterChain}
    iptables -w -t mangle -A ${filterChain} -o ve-+ -m conntrack --ctstate NEW -m conntrack ! --ctstate DNAT -j DROP
    iptables -w -t mangle -A ${filterChain} -i ve-+ ! -o ${config.my.lan} -m conntrack --ctstate NEW -j DROP
    iptables -w -t mangle -A FORWARD -j ${filterChain}
  '';
in
{
  options.services.headscales = lib.mkOption {
    type = lib.types.attrsOf (lib.types.submodule instance);
    default = { };
    description = "headscale servers, each in a container named after it (at most 11 characters).";
  };

  config = lib.mkIf (cfg != { }) {
    assertions = [
      {
        assertion = lib.allUnique (lib.mapAttrsToList (_: icfg: icfg.id) cfg);
        message = "services.headscales: every instance needs its own id.";
      }
      {
        # nixpkgs asserts this only on old kernels; the host interface is ve-<name>.
        assertion = lib.all (name: lib.stringLength name <= 11) (lib.attrNames cfg);
        message = "services.headscales: instance names are at most 11 characters.";
      }
    ];

    containers = lib.mapAttrs container cfg;

    users.users.headscale = {
      inherit uid;
      group = "headscale";
      isSystemUser = true;
    };
    users.groups.headscale.gid = uid;

    systemd.tmpfiles.rules = [
      "d ${stateRoot} 0751 root root -"
    ]
    ++ lib.concatLists (
      lib.mapAttrsToList (name: _: [
        "d ${stateRoot}/${name} 2770 headscale headscale -"
        "d ${stateRoot}/${name}/run 0700 headscale headscale -"
        # SQLite creates a db 0644 less the umask, so never group-writable,
        # and gives its -wal/-shm the db's mode. An empty file is a valid
        # empty db; created 0660 here, Litestream (group headscale) can write
        # all three. Also heals a db copied in at migration.
        "f ${stateRoot}/${name}/db.sqlite 0660 headscale headscale -"
      ]) cfg
    );

    environment.systemPackages = lib.mapAttrsToList (name: _: cli name) cfg;

    networking.nat = {
      enable = true;
      internalInterfaces = [ "ve-+" ];
      externalInterface = config.my.lan;
      # extraStopCommands also runs before every start, so a reload starts clean.
      extraCommands = lib.concatStrings (lib.mapAttrsToList forward cfg) + filterStart;
      extraStopCommands = filterStop;
    };

    # The container module configures the host end; networkd would add competing addresses.
    systemd.network.networks."10-ve-headscales" = {
      matchConfig.Name = lib.concatMapStringsSep " " (name: "ve-${name}") (lib.attrNames cfg);
      linkConfig.Unmanaged = true;
    };
  };
}

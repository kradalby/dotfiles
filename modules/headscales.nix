# headscale's NixOS module runs one instance per host, hence the containers.
# State stays on the host: Litestream, restic and the CLIs run there.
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
  # Not in nixpkgs' ids.nix. Host and containers share it through the bind mount.
  uid = 350;
  # The shared proxy on gw.giga is the only client of the HTTP listeners.
  gw = lib.head (
    lib.splitString "/" (lib.importJSON ../machines/gw.giga/network.json).segments.internal.address4
  );
  hostAddress = icfg: "10.250.${toString icfg.id}.1";
  localAddress = icfg: "10.250.${toString icfg.id}.2";
  httpPort = icfg: 8080 + icfg.id;
  metricsPort = icfg: 9090 + icfg.id;
  # Own 0700 directory: headscale creates the socket 0770 before it chmods it,
  # and Litestream's group can write the state dir. Sticky, so the group cannot
  # swap run/ for its own.
  socket = name: "${stateRoot}/${name}/run/headscale.socket";
  # Shared with common/litestream-promote.sh, so no hold lands inside a promotion.
  lockFile = "/run/litestream-promote.lock";
  # setgid: every file stays group headscale whoever creates it first.
  # sticky: group members rename or delete only their own entries.
  stateMode = "3770";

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
      # Not a second line behind the host's guard on the metrics path:
      # tailscaled masquerades forwarded tailnet traffic to the host's veth
      # address, which this admits, so there the guard alone decides.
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
            dns.nameservers.global = lib.mkDefault [
              "9.9.9.9"
              "149.112.112.112"
              "2620:fe::fe"
              "2620:fe::9"
            ];
            prefixes.allocation = lib.mkDefault "random";
          }
          {
            server_url = icfg.serverUrl;
            dns.base_domain = icfg.baseDomain;
            metrics_listen_addr = "0.0.0.0:9090";
            # In the bind mount, so the host CLI reaches it.
            unix_socket = "/var/lib/headscale/run/headscale.socket";
            # The socket is unauthenticated admin and Litestream shares the group.
            unix_socket_permission = "0700";
            trusted_proxies = [ "${gw}/32" ];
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

      # Litestream (group headscale) may create the WAL first; without this
      # headscale cannot open it and crash-loops.
      systemd.services.headscale.serviceConfig = {
        StateDirectoryMode = lib.mkForce stateMode;
        UMask = lib.mkForce "0007";
      };
    };
  };

  # An ambient HEADSCALE_* address and API key would win over the socket, and
  # without a named config the CLI searches /etc, XDG dirs and the working dir.
  cli =
    name:
    pkgs.writeShellScriptBin "headscale-${name}" ''
      unset "''${!HEADSCALE_@}"
      export HEADSCALE_CONFIG=${
        (pkgs.formats.yaml { }).generate "headscale-${name}-cli.yaml" { unix_socket = socket name; }
      } HEADSCALE_CHECK_UPDATES=false
      exec ${lib.getExe pkgs.headscale} "$@"
    '';

  # LOCAL: transit traffic on these ports passes.
  forward = _: icfg: ''
    iptables -w -t nat -A nixos-nat-pre -i ${config.my.lan} -s ${gw} -m addrtype --dst-type LOCAL \
      -p tcp --dport ${toString (httpPort icfg)} -j DNAT --to-destination ${localAddress icfg}:8080
    iptables -w -t nat -A nixos-nat-pre -i tailscale0 -m addrtype --dst-type LOCAL \
      -p tcp --dport ${toString (metricsPort icfg)} -j DNAT --to-destination ${localAddress icfg}:9090
  '';

  # In mangle because tailscaled puts its own accepts first in filter FORWARD.
  # Containers reach only public addresses: all they use (DNS, OIDC, the Gigahost
  # API) is public, and nothing private should be reachable from them.
  guardChain = "headscales-fwd";
  guardRules = pkgs.writeText "headscales-guard.rules" ''
    *mangle
    :${guardChain} - [0:0]
    ${lib.concatMapStrings (r: "-A ${guardChain} ${r}\n") (
      lib.concatLists (lib.mapAttrsToList guardFor cfg)
    )}
    COMMIT
  '';
  guardFor =
    name: icfg:
    [
      "-i ${config.my.lan} -s ${gw} -o ve-${name} -p tcp -d ${localAddress icfg} --dport 8080 -m conntrack --ctstate DNAT --ctorigdstport ${toString (httpPort icfg)} -j RETURN"
      "-i tailscale0 -o ve-${name} -p tcp -d ${localAddress icfg} --dport 9090 -m conntrack --ctstate DNAT --ctorigdstport ${toString (metricsPort icfg)} -j RETURN"
      ''-o ve-${name} -m conntrack --ctstate NEW -m comment --comment "${name} in" -j DROP''
      ''-i ve-${name} ! -o ${config.my.lan} -m conntrack --ctstate NEW -m comment --comment "${name} out" -j DROP''
    ]
    ++ map (
      net:
      ''-i ve-${name} -d ${net} -m conntrack --ctstate NEW -m comment --comment "${name} private" -j DROP''
    ) privateNets;
  privateNets = [
    "10.0.0.0/8"
    "172.16.0.0/12"
    "192.168.0.0/16"
    "100.64.0.0/10"
    "169.254.0.0/16"
  ];
  iptables = lib.getExe' config.networking.firewall.package;
  guardApply = pkgs.writeShellScript "headscales-guard-apply" ''
    set -eu
    ${iptables "iptables-restore"} -w --noflush ${guardRules}
    ${iptables "iptables"} -w -t mangle -C FORWARD -j ${guardChain} 2>/dev/null ||
      ${iptables "iptables"} -w -t mangle -I FORWARD -j ${guardChain}
  '';
  # A failed probe must not pass for absence.
  guardRemove = pkgs.writeShellScript "headscales-guard-remove" ''
    set -eu
    ipt() { ${iptables "iptables"} -w -t mangle "$@"; }
    has() {
      local l
      l=$(ipt -S) || { echo "cannot list the mangle table" >&2; exit 1; }
      [[ $'\n'$l$'\n' == *$'\n'"$1"$'\n'* ]]
    }
    while has "-A FORWARD -j ${guardChain}"; do
      ipt -D FORWARD -j ${guardChain}
    done
    if has "-N ${guardChain}"; then
      ipt -F ${guardChain}
      ipt -X ${guardChain}
    fi
  '';
  # The text names the holder; litestream-promote writes this file too.
  fenceCheck =
    name:
    pkgs.writeShellScript "headscales-fence-check-${name}" ''
      f=${stateRoot}/${name}/.fenced
      if [ -e "$f" ]; then
        echo "$f exists, held by: $(cat "$f"). Not starting." >&2
        exit 1
      fi
    '';
  # Not in tmpfiles.rules: at boot those do not wait for a missing mount and would
  # start fresh state under it. The container unit requires the mount; a run by
  # hand has to check.
  stateSetup =
    name:
    pkgs.writeShellApplication {
      name = "headscales-state-${name}";
      runtimeInputs = [
        config.systemd.package
        pkgs.coreutils
        pkgs.util-linux
      ];
      text = ''
        ${lib.optionalString (config.fileSystems ? ${stateRoot}) ''
          mountpoint -q ${stateRoot} ||
            { echo "${stateRoot} is not mounted; not creating state on the root filesystem" >&2; exit 1; }
        ''}
        case ''${1-} in
          "") ;;
          hold)
            # First and synced: from here no boot or switch starts it. An existing
            # fence is someone's hold and stays.
            f=${stateRoot}/${name}/.fenced
            mkdir -p ${stateRoot}/${name}
            # A read-only open is enough to flock.
            (umask 077 && : >>${lockFile})
            exec 9<${lockFile}
            flock -n 9 || { echo "waiting for ${lockFile} (a promotion or hold is running)" >&2; flock 9; }
            held=
            # An empty one names no holder. Renamed into place: never half written.
            if [ -s "$f" ]; then
              held=1
            else
              t=$(mktemp "$f.XXXXXX")
              echo lost-state >"$t"
              sync "$t"
              mv -fT "$t" "$f"
            fi
            sync "$f" ${stateRoot}/${name} ${stateRoot}
            echo "${name} is held by: $(cat "$f")"
            # Litestream would ship the empty database created below.
            systemctl stop ${
              lib.escapeShellArgs (
                [ "container@${name}" ] ++ lib.optional config.services.litestream.enable "litestream"
              )
            }
            # lost-state is this command's own: finish a hold that stopped half-way.
            if [ -n "$held" ] && [ "$(cat "$f")" != lost-state ]; then exit 0; fi
            ;;
          *) echo "usage: headscales-state-${name} [hold]" >&2; exit 1 ;;
        esac
        exec systemd-tmpfiles --create ${pkgs.writeText "headscales-${name}.conf" ''
          d ${stateRoot} 0751 root root -
          d ${stateRoot}/${name} ${stateMode} headscale headscale -
          d ${stateRoot}/${name}/run 0700 headscale headscale -
          # SQLite never makes a db group-writable and gives -wal/-shm its mode;
          # Litestream has to write all three.
          f ${stateRoot}/${name}/db.sqlite 0660 headscale headscale -
        ''}
      '';
    };
  # The guard unit being active is no proof: a failed reload keeps the old rules,
  # which have none for a new instance.
  guardCheck =
    name: icfg:
    pkgs.writeShellScript "headscales-guard-check-${name}" ''
      set -eu
      ipt() { ${iptables "iptables"} -w -t mangle "$@"; }
      ipt -C FORWARD -j ${guardChain}
      ${lib.concatMapStrings (r: "ipt -C ${guardChain} ${r}\n") (guardFor name icfg)}
    '';
  containerUnits = map (name: "container@${name}.service") (lib.attrNames cfg);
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

    environment.systemPackages = lib.concatMap (name: [
      (cli name)
      (stateSetup name)
    ]) (lib.attrNames cfg);

    networking.nat = {
      enable = true;
      internalInterfaces = map (name: "ve-${name}") (lib.attrNames cfg);
      externalInterface = config.my.lan;
      extraCommands = lib.concatStrings (lib.mapAttrsToList forward cfg);
    };

    systemd.services =
      lib.mapAttrs' (
        name: icfg:
        lib.nameValuePair "container@${name}" {
          serviceConfig.ExecStartPre = [
            (fenceCheck name)
            # After the fence: a held instance's files stay as they are.
            (lib.getExe (stateSetup name))
            (guardCheck name icfg)
          ];
        }
      ) cfg
      // {
        headscales-guard = {
          description = "Forwarding guard for the headscale containers";
          before = containerUnits;
          requiredBy = containerUnits;
          # Not in the firewall's scripts: a failed reload there runs their stop script
          # and would leave the containers open. Reload, because a restart would stop
          # the containers with it.
          reloadIfChanged = true;
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = guardApply;
            ExecReload = guardApply;
            # Runs from the old generation's unit when the last instance goes.
            ExecStop = guardRemove;
          };
        };
      };

    # The container module configures the host end; networkd would add competing addresses.
    systemd.network.networks."10-ve-headscales" = {
      matchConfig.Name = lib.concatMapStringsSep " " (name: "ve-${name}") (lib.attrNames cfg);
      linkConfig.Unmanaged = true;
    };
  };
}

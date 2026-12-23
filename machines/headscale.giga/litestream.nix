{
  config,
  lib,
  pkgs,
  ...
}:
let
  instances = config.services.headscales;
  # litestream-promote runs it before anything changes.
  promoteCheck =
    name: icfg:
    pkgs.writeShellApplication {
      name = "headscale-promote-check-${name}";
      runtimeInputs = [ pkgs.util-linux ];
      text = ''
        d=/var/lib/headscales/${name}
        case "$*" in
          "" | -new-identity) ;;
          *) echo "unknown flags: $* (this database takes -new-identity)" >&2; exit 1 ;;
        esac
        mountpoint -q /var/lib/headscales ||
          { echo "/var/lib/headscales is not mounted (storage.nix); not touching the root filesystem" >&2; exit 1; }
        [ -d "$d" ] ||
          { echo "$d is missing; hold and recreate a lost one with headscales-state-${name} hold (README.md)" >&2; exit 1; }
      ''
      # Without the key there, the server makes a new identity.
      + lib.optionalString (icfg.noiseKeyFile == null) ''
        [ -e "$d/noise_private.key" ] || [ "$*" = -new-identity ] ||
          { echo "$d/noise_private.key is missing: ${name} would start with a new identity. Put it back (README.md), or add -new-identity" >&2; exit 1; }
      '';
    };
in
{
  imports = [ ../../common/litestream.nix ];

  # With no instances common/litestream.nix drops the litestream user, so
  # nothing here may remain.
  config = lib.mkIf (instances != { }) {
    my.litestream.databases = lib.mapAttrsToList (name: icfg: {
      name = "headscale-${name}.sqlite";
      path = "/var/lib/headscales/${name}/db.sqlite";
      summary = "select (select count(*) from users) as users, (select count(*) from nodes) as nodes, (select max(updated_at) from nodes) as last_node_update;";
      promote = {
        # Its fence check is in modules/headscales.nix.
        units = [ "container@${name}" ];
        owner = "headscale:headscale";
        # Excluded from restic (restic.nix).
        workDir = "/var/lib/headscales/.promote";
        ready = "/run/current-system/sw/bin/headscale-${name} users list";
        check = lib.getExe (promoteCheck name icfg);
      };
    }) instances;

    users.users.litestream.extraGroups = [ "headscale" ];

    # Scraped by core.oracldn's Prometheus over the tailnet (services.md).
    networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 54909 ];

    # `after` orders only units started together; UMask and the setgid state dir
    # cover the rest. No `wants`: a Litestream restart must not start a container
    # an operator stopped.
    systemd.services.litestream = {
      # Or it would create files on the root filesystem.
      unitConfig.RequiresMountsFor = [ "/var/lib/headscales" ];
      serviceConfig.UMask = "0007";
      after = map (name: "container@${name}.service") (lib.attrNames instances);
    };
  };
}

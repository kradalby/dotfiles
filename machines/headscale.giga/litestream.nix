{ config, lib, ... }:
let
  instances = lib.attrNames config.services.headscales;
in
{
  imports = [ ../../common/litestream.nix ];

  # Inert until kradalby adds the garage key: common/litestream.nix reads it
  # as soon as any database is listed.
  config = lib.mkIf (builtins.pathExists ../../secrets/litestream-giga.age) {
    my.litestream.databases = map (name: {
      name = "headscale-${name}.sqlite";
      path = "/var/lib/headscales/${name}/db.sqlite";
    }) instances;

    users.users.litestream.extraGroups = [ "headscale" ];

    # Scraped by core.oracldn's Prometheus over the tailnet (services.md).
    networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 54909 ];

    # At boot this usually lets headscale create the -wal/-shm first; `after`
    # only orders units started together, so the setgid state dir and this
    # UMask cover every other order. No `wants`: restarting Litestream must not
    # start a container an operator stopped on purpose.
    systemd.services.litestream = {
      serviceConfig.UMask = "0007";
      after = map (name: "container@${name}.service") instances;
    };
  };
}

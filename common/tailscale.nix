{
  config,
  lib,
  ...
}:
let
  cfg = config.services.tailscale;
  hostname = builtins.replaceStrings [ ".fap.no" "." ] [ "" "-" ] config.networking.fqdn;
in
{
  imports = [ ./exit-guard.nix ];

  # Extend the upstream Tailscale submodule with convenience options
  # for tags and route advertisement. These translate to extraSetFlags
  # and extraUpFlags automatically.
  options.services.tailscale = lib.mkOption {
    type = lib.types.submodule {
      options = {
        tags = lib.mkOption {
          description = ''
            List of tags to advertise to other nodes.
          '';
          type = lib.types.listOf lib.types.str;
          default = [ ];
        };
        advertiseRoutes = lib.mkOption {
          description = ''
            List of routes to advertise to other nodes.
          '';
          type = lib.types.listOf lib.types.str;
          default = [ ];
        };
        acceptRoutes = lib.mkOption {
          description = ''
            Whether to use the routes other nodes advertise.
          '';
          type = lib.types.bool;
          default = true;
        };
        exitNode = lib.mkOption {
          description = ''
            Whether to offer this host as an exit node. Adds tag:exit, which
            the tailnet policy approves exit nodes by.
          '';
          type = lib.types.bool;
          default = false;
        };
      };
    };
  };

  # Every userspace instance gets an outbound SOCKS5+HTTP proxy by default.
  # All plural instances share :1056. A second one on a host trips the module's
  # proxy port assertion; give it its own port.
  options.services.tailscales = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule {
        config = {
          proxy = lib.mkDefault "both";
          proxyListenAddress = lib.mkDefault "localhost:1056";
        };
      }
    );
  };

  config = {
    # Primary Tailscale instance: upstream SaaS (kradalby.no tailnet).
    # TUN mode with full routing features.
    services.tailscale = {
      enable = true;

      authKeyFile = config.age.secrets.tailscale-preauthkey.path;
      useRoutingFeatures = "both";

      # Outbound SOCKS5+HTTP proxy on the module default localhost:1055.
      proxy = "both";

      tags = lib.optional cfg.exitNode "tag:exit";

      # Exit node and routes also when off or empty: tailscaled keeps the last
      # value of a flag that is left out.
      extraSetFlags = [
        "--ssh=true"
        "--accept-dns=true"
        "--accept-routes=${lib.boolToString cfg.acceptRoutes}"
        "--advertise-exit-node=${lib.boolToString cfg.exitNode}"
        "--advertise-connector"
        "--advertise-routes=${builtins.concatStringsSep "," cfg.advertiseRoutes}"
        "--webclient=true"
        "--hostname=${hostname}"
      ];

      # Also on up: set runs only after the join, and until then the node goes
      # by its OS hostname. Rex serve starts in between and keeps that name.
      extraUpFlags = [
        "--hostname=${hostname}"
      ]
      ++ lib.optional (
        (builtins.length cfg.tags) > 0
      ) "--advertise-tags=${builtins.concatStringsSep "," cfg.tags}";
    };
  };
}

{ config, lib, ... }:

with lib;

let
  cfg = config.services.vhost;

  vhostType = types.attrsOf (
    types.submodule (_: {
      options = {
        proxyPass = mkOption {
          type = types.str;
          description = "Target passed to nginx `proxy_pass`.";
          example = "http://127.0.0.1:9000";
        };

        proxyWebsockets = mkOption {
          type = types.bool;
          default = true;
          description = "Whether to enable websocket proxying for the vhost.";
        };

        basicAuthFile = mkOption {
          type = types.nullOr (types.either types.path types.str);
          default = null;
          description = "Optional path to a htpasswd file for HTTP basic auth.";
        };

        allowCors = mkOption {
          type = types.bool;
          default = false;
          description = "Append permissive CORS headers to the default location.";
        };

        extraConfig = mkOption {
          type = types.lines;
          default = "";
          description = "Directives appended to the default `/` location, e.g. timeouts or buffering.";
          example = "proxy_buffering off;";
        };

        denyPaths = mkOption {
          type = types.listOf types.str;
          default = [ ];
          description = "Path prefixes answered with 403 instead of being proxied.";
          example = [ "/metrics" ];
        };

        acmeHttp01 = mkOption {
          type = types.bool;
          default = false;
          description = ''
            Get the certificate by HTTP-01 on this vhost instead of the default
            DNS-01, for names in zones the DNS provider credentials cannot edit.
            The name must already resolve to this host.
          '';
        };
      };
    })
  );

  corsHeaders = ''
    add_header 'Access-Control-Allow-Origin' '*' always;
    add_header 'Access-Control-Allow-Methods' 'GET, POST, OPTIONS' always;
    add_header 'Access-Control-Allow-Headers' 'DNT,User-Agent,X-Requested-With,If-Modified-Since,Cache-Control,Content-Type,Range' always;
    add_header 'Access-Control-Expose-Headers' 'Content-Length,Content-Range' always;
  '';
in
{
  options.services.vhost = mkOption {
    type = vhostType;
    default = { };
    description = ''
      Opinionated nginx vhost helper where the attribute name is the domain.

      Each entry provisions an ACME certificate and creates the corresponding
      `services.nginx.virtualHosts.<domain>` definition with sane defaults.
    '';
    example = literalExpression ''
      {
        "example.com" = {
          proxyPass = "http://127.0.0.1:4000";
          basicAuthFile = config.age.secrets.my-basic-auth.path;
        };
      }
    '';
  };

  config = mkIf (cfg != { }) {
    security.acme.certs = mapAttrs (
      domain: vhostCfg:
      {
        inherit domain;
      }
      // optionalAttrs vhostCfg.acmeHttp01 {
        # nginx serves the challenge from acmeRoot once dnsProvider is null.
        dnsProvider = null;
        environmentFile = null;
        webroot = config.services.nginx.virtualHosts.${domain}.acmeRoot;
      }
    ) cfg;

    services.nginx.virtualHosts = mapAttrs (domain: vhostCfg: {
      forceSSL = true;
      useACMEHost = domain;
      locations = {
        "/" = {
          proxyPass = vhostCfg.proxyPass;
          proxyWebsockets = vhostCfg.proxyWebsockets;
          extraConfig = optionalString vhostCfg.allowCors corsHeaders + vhostCfg.extraConfig;
        };
      }
      // genAttrs vhostCfg.denyPaths (_: {
        extraConfig = "deny all;";
      });
      basicAuthFile = vhostCfg.basicAuthFile;
      extraConfig = ''
        access_log /var/log/nginx/${domain}.access.log;
      '';
    }) cfg;
  };
}

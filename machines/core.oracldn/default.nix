{
  config,
  pkgs,
  lib,
  ...
}:
{
  imports = [
    ../../common
    ./hardware-configuration.nix
    ../../common/acme.nix
    (import ../../common/acme-via-gw.nix [
      "hvor.kradalby.no"
      "kradalby.no"
      "leidenquiz.kradalby.no"
    ])
    ../../common/nginx.nix
    ../../common/containers.nix

    ../../common/tailscale.nix
    ../../common/oci-gateway.nix
    ../../common/tsnixcache-client.nix

    ./restic.nix
    ./kuma.nix
    ./monitoring.nix
    ./slo.nix
    ./grafana.nix
    ./grafana-mcp.nix
    ./mcphub.nix
    ./picnic-mcp.nix
    ./postgres.nix
    ./stirling-pdf.nix
    ./freshrss.nix
    ./litestream.nix

    ./headscale.nix
    ./umami.nix
    ./golink.nix
    ./asparges.nix
    ./exporter.nix
  ];

  # Moved to web.giga. Until DNS caches expire, pass their visitors on to gw.
  services.vhost = lib.genAttrs [ "hvor.kradalby.no" "kradalby.no" "leidenquiz.kradalby.no" ] (_: {
    proxyPass = "https://185.243.216.95";
    extraConfig = ''
      proxy_ssl_server_name on;
      proxy_ssl_name $host;
      proxy_ssl_verify on;
      # Let's Encrypt's chain has two intermediates, nginx allows one.
      proxy_ssl_verify_depth 3;
      proxy_ssl_trusted_certificate /etc/ssl/certs/ca-certificates.crt;
    '';
  });

  my.wan = "enp0s3";
  my.lan = "enp1s0";

  networking = {
    hostName = "core";
    domain = "oracldn.fap.no";
    usePredictableInterfaceNames = lib.mkForce true;
    interfaces = {
      "${config.my.wan}" = {
        useDHCP = true;
        # Stable reserved public IP (152.67.129.235) NATs to this
        # secondary private IP; DHCP keeps the primary private IP,
        # which carries the ephemeral public IP.
        ipv4.addresses = [
          {
            address = "192.168.122.10";
            prefixLength = 24;
          }
        ];
        ipv6.addresses = [
          {
            address = "2603:c020:c013:2600::10";
            prefixLength = 64;
          }
        ];
      };

      ${config.my.lan} = {
        useDHCP = false;
        ipv4.addresses = [
          {
            address = "10.66.0.2";
            prefixLength = 24;
          }
        ];
        tempAddress = "disabled";
      };
    };

  };

  my.ociGateway = {
    enable = true;
    gatewayAddress = "10.66.0.2";
    # headscale DERP STUN. headscale.nix also opens this, but the gateway
    # lists are mkForce'd — extra ports must live here to take effect.
    extraUDPPorts = [ 3478 ];
    extraTrustedInterfaces = [ "docker0" ];
  };

  services.tailscale = {
    advertiseRoutes = [ "10.66.0.0/16" ];
    tags = [
      "tag:backup-client"
      "tag:gateway"
      "tag:monitoring"
      "tag:server"
    ];
  };

  # This value determines the NixOS release from which the default
  # settings for stateful data, like file locations and database versions
  # on your system were taken. It‘s perfectly fine and recommended to leave
  # this value at the release version of the first install of this system.
  # Before changing this value read the documentation for this option
  # (e.g. man configuration.nix or on https://nixos.org/nixos/options.html).
  system.stateVersion = "24.05"; # Did you read the comment?
}

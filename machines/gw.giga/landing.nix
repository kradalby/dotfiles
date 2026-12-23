# Static pages for names without a service, for gw itself and for its bare
# addresses.
{ config, lib, ... }:
let
  net = builtins.fromJSON (builtins.readFile ./network.json);
  address = cidr: lib.head (lib.splitString "/" cidr);
  publicV4 = address net.wan.address4;
  publicV6 = address net.wan6.address6;

  # Name to page and further names. A name gets its own page here.
  sites = {
    "fap.no" = {
      root = ./landing;
      aliases = [ "www.fap.no" ];
    };
    "dalby.cc" = {
      root = ./landing;
      aliases = [ "www.dalby.cc" ];
    };
    "klatrerosen.no" = {
      root = ./landing;
      aliases = [ "www.klatrerosen.no" ];
    };
    "kavik.no" = {
      root = ./landing;
      aliases = [ "www.kavik.no" ];
    };
    ${config.networking.fqdn} = {
      root = ./landing;
      aliases = [ "giga.fap.no" ];
    };
  };

  page = name: root: {
    forceSSL = true;
    useACMEHost = name;
    inherit root;
    extraConfig = ''
      access_log /var/log/nginx/${name}.access.log;
    '';
  };
in
{
  security.acme.certs = lib.mapAttrs (_: site: { extraDomainNames = site.aliases or [ ]; }) sites // {
    # Apart from the names, so a DNS fault cannot stop its renewal.
    gw-ip = {
      domain = publicV4;
      extraDomainNames = [ publicV6 ];
      # Let's Encrypt certifies IP addresses only for 160 h.
      profile = "shortlived";
      renewInterval = "hourly";
      renewJitter = "10m";
    };
  };

  services.nginx = {
    # Adding a name must not drop the other names' open connections.
    enableReload = true;

    virtualHosts =
      lib.mapAttrs (name: site: page name site.root // { serverAliases = site.aliases or [ ]; }) sites
      // {
        gw-ip = page "gw-ip" ./landing // {
          serverName = publicV4;
          serverAliases = [ "[${publicV6}]" ];
        };

        # A client that opens an IP address sends no SNI, so TLS answers any
        # unknown name with the address certificate. HTTP then gets no answer.
        "_" = {
          default = true;
          addSSL = true;
          useACMEHost = "gw-ip";
          locations."/".return = "444";
        };
      };
  };
}

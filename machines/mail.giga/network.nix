# dmz: Incus network behind gw.giga's NAT, always attached.
# wan: the public pair on the provider LAN, hot-added; no host-side filter.
{ config, lib, ... }:
let
  cfg = config.mail;
in
{
  options.mail = {
    publicListeners = lib.mkEnableOption "HTTPS, submission and IMAP (443, 465, 993) on wan";
    inboundSmtp = lib.mkEnableOption "SMTP (25) on wan, with publicListeners";
  };

  config = {
    # A hot-added NIC can take any PCI slot.
    systemd.network.links = {
      "10-dmz" = {
        matchConfig.MACAddress = "10:66:6a:69:30:13";
        linkConfig.Name = "dmz";
      };
      "10-wan" = {
        matchConfig.MACAddress = "10:66:6a:69:00:13";
        linkConfig.Name = "wan";
      };
    };
    networking.tempAddresses = "disabled";
    # Incus keys the fixed DHCPv6 lease on the MAC.
    systemd.network.config.dhcpV6Config.DUIDType = "link-layer";

    systemd.network.networks = {
      "30-dmz" = {
        matchConfig.Name = "dmz";
        DHCP = "yes";
        networkConfig.IPv6PrivacyExtensions = "no";
        # Above wan's: dmz only carries traffic until wan is attached.
        dhcpV4Config.RouteMetric = 2048;
        ipv6AcceptRAConfig.RouteMetric = 1024;
        linkConfig.RequiredForOnline = "routable";
      };
      "30-wan" = {
        matchConfig.Name = "wan";
        address = [
          "185.243.216.96/24"
          "2a03:94e0:ffff:185:243:216:0:96/118"
        ];
        routes = [
          {
            Gateway = "185.243.216.1";
            Metric = 512;
          }
          {
            Gateway = "2a03:94e0:ffff:185:243:216:0:1";
            Metric = 512;
          }
        ];
        # The provider filters wan to the pair and the EUI-64 link-local.
        networkConfig = {
          IPv6AcceptRA = false;
          IPv6PrivacyExtensions = "no";
          IPv6LinkLocalAddressGenerationMode = "eui64";
        };
        linkConfig.RequiredForOnline = "no";
      };
    };

    networking.nftables.enable = true;
    networking.firewall = {
      # Two default routes: a reply may arrive on the other NIC.
      checkReversePath = "loose";
      # Fleet defaults open nothing here; tailscale0 opens per port.
      allowedTCPPorts = lib.mkForce [ ];
      allowedUDPPorts = lib.mkForce [ ];
      allowedUDPPortRanges = lib.mkForce [ ];
      interfaces.wan.allowedTCPPorts = lib.optionals cfg.publicListeners (
        [
          443
          465
          993
        ]
        ++ lib.optional cfg.inboundSmtp 25
      );
    };
    services.openssh.openFirewall = lib.mkForce false;

    # gw's NAT address is shared and must never send mail.
    networking.nftables.tables.mail-smtp = {
      family = "inet";
      content = ''
        chain output {
          type filter hook output priority filter; policy accept;
          oifname "dmz" tcp dport 25 drop
        }
      '';
    };
  };
}

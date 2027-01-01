# Subnet router and exit node for ldn. Imported by two hosts, so that one can
# be down: Tailscale fails over only between identical prefixes.
{
  services.tailscale = {
    exitNode = true;
    # Else the standby would send its own LAN through the other one.
    acceptRoutes = false;
    advertiseRoutes = [
      "10.65.0.0/24"
      # The IoT VLAN (unifi vlan 156): core.oracldn's tasmota and homewizard
      # exporters reach the *.ldn devices through it. Needs the unifi LAN->IoT
      # firewall to permit the probe.
      "192.168.156.0/24"
    ];
    tags = [ "tag:gateway" ];
  };
}

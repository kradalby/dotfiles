# Fleet outbound SMTP relay: every host's nullmailer, Grafana and Alertmanager
# send here, and Gigahost's filter takes it from there by source address, no
# auth. It blocks :587 for hosted addresses, so :25.
{ config, lib, ... }:
{
  # This host runs the relay itself, not the send-only spool.
  services.nullmailer.enable = lib.mkForce false;

  services.postfix = {
    enable = true;
    setSendmail = true;
    settings.main = {
      myhostname = config.networking.fqdn;
      myorigin = config.networking.fqdn;
      relayhost = [ "[spamvask.terrahost.no]:25" ];
      # The tailnet, and guests on `internal`.
      mynetworks = [
        "127.0.0.0/8"
        "[::1]/128"
        "100.64.0.0/10"
        "[fd7a:115c:a1e0::]/48"
        "10.60.10.0/24"
      ];
      inet_interfaces = "all";
      smtp_tls_security_level = "may";
    };
    rootAlias = "kristoffer@dalby.cc";
    extraAliases = "kradalby: root";
  };

  # tailscale0 is trusted (network.nix), limited by tag:smtp in the tailnet
  # policy. Never open this on a WAN interface: that makes an open relay.
  networking.firewall.interfaces.lan-internal.allowedTCPPorts = [ 25 ];

  services.prometheus.exporters.postfix = {
    enable = true;
    systemd.enable = true;
  };
}

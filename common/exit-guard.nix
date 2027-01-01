# tailscaled lets exit node users connect to the host's own public addresses:
# to it they are part of the internet. It also accepts all input from
# tailscale0, so every port there would be open past the tailnet policy. Here
# exit users get what the internet gets.
{ config, lib, ... }:
let
  firewall = config.networking.firewall;
  nftables = config.networking.nftables;

  # Not in the policy's autogroup:internet, so exit use alone reaches none of
  # them. Another grant let the packet in: for the tailnet address, a Tailscale
  # Service, or the host's address in a subnet it routes.
  private4 = [
    "10.0.0.0/8"
    "100.64.0.0/10"
    "169.254.0.0/16"
    "172.16.0.0/12"
    "192.168.0.0/16"
  ];
  private6 = [
    "fc00::/7"
    "fe80::/10"
  ];

  # The ports open on every interface, so on the public one.
  publicPorts =
    proto: ports: ranges:
    map (p: "-p ${proto} --dport ${toString p}") ports
    ++ map (r: "-p ${proto} --dport ${toString r.from}:${toString r.to}") ranges;
  public =
    publicPorts "tcp" firewall.allowedTCPPorts firewall.allowedTCPPortRanges
    ++ publicPorts "udp" firewall.allowedUDPPorts firewall.allowedUDPPortRanges;

  pass =
    iptables: lib.concatMapStrings (match: "${iptables} -t mangle -A exit-guard ${match} -j RETURN\n");

  remove = ''
    ip46tables -t mangle -D INPUT -i tailscale0 -j exit-guard 2>/dev/null || true
    ip46tables -t mangle -F exit-guard 2>/dev/null || true
    ip46tables -t mangle -X exit-guard 2>/dev/null || true
  '';
in
{
  config = lib.mkIf config.services.tailscale.exitNode {
    assertions = [
      {
        assertion = nftables.enable -> nftables.tables ? gw-guard;
        message = "common/exit-guard.nix guards exit nodes on the iptables firewall only; gw.giga brings its own gw-guard table.";
      }
    ];

    networking.firewall = lib.mkIf (!nftables.enable) {
      # In mangle because tailscaled puts its own accept first in filter INPUT.
      extraCommands = ''
        ${remove}
        ip46tables -t mangle -N exit-guard
        ${pass "ip46tables" ([ "-m conntrack --ctstate ESTABLISHED,RELATED" ] ++ public)}
        ${pass "iptables -w" (map (net: "-d ${net}") private4 ++ [ "-p icmp" ])}
        ${lib.optionalString config.networking.enableIPv6 (
          pass "ip6tables -w" (map (net: "-d ${net}") private6 ++ [ "-p icmpv6" ])
        )}
        ip46tables -t mangle -A exit-guard -j DROP
        ip46tables -t mangle -A INPUT -i tailscale0 -j exit-guard
      '';
      extraStopCommands = remove;
    };
  };
}

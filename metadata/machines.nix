# Where each scraped machine lives and what it is, keyed by the dashed tailnet
# name (matches the `host` label). core.oracldn's Prometheus stamps both onto
# scrape targets whose `host` is one of these machines, so dashboards and
# alerts group by them instead of guessing from the name. Pushgateway series
# bring their own labels and get neither. Evaluation fails while a NixOS host
# or IncusOS hypervisor is missing here, or a kind=vm machine has no
# hypervisor (machines/core.oracldn/monitoring.nix).
#
# site: physical or provider location.
#   ldn, tjoda, bassan  homes
#   giga                Gigahost datacenter
#   oracldn, oracfurt   Oracle Cloud London, Frankfurt
#   isc                 where rpisc runs
# kind:
#   metal    NixOS on bare metal
#   vm       NixOS guest on one of our hypervisors
#   cloud    NixOS on a cloud provider's VM
#   incusos  IncusOS hypervisor (immutable, not a flake host)
{
  core-ldn = {
    site = "ldn";
    kind = "incusos";
  };
  dev-ldn = {
    site = "ldn";
    kind = "vm";
  };
  home-ldn = {
    site = "ldn";
    kind = "vm";
  };
  proton-ldn = {
    site = "ldn";
    kind = "vm";
  };
  storage-ldn = {
    site = "ldn";
    kind = "vm";
  };
  ts1p-ldn = {
    site = "ldn";
    kind = "vm";
  };

  core-giga = {
    site = "giga";
    kind = "incusos";
  };
  gw-giga = {
    site = "giga";
    kind = "vm";
  };
  headscale-giga = {
    site = "giga";
    kind = "vm";
  };
  dev-giga = {
    site = "giga";
    kind = "vm";
  };
  hermes = {
    site = "giga";
    kind = "vm";
  };
  web-giga = {
    site = "giga";
    kind = "vm";
  };
  gigabuilder = {
    site = "giga";
    kind = "metal";
  };
  garnix = {
    site = "giga";
    kind = "vm";
  };

  core-tjoda = {
    site = "tjoda";
    kind = "metal";
  };
  storage-bassan = {
    site = "bassan";
    kind = "metal";
  };

  core-oracldn = {
    site = "oracldn";
    kind = "cloud";
  };
  dev-oracfurt = {
    site = "oracfurt";
    kind = "cloud";
  };

  rpisc = {
    site = "isc";
    kind = "metal";
  };
}

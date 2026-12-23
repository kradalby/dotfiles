# Rules generated and tested beside each service's code. A list of its own so
# checks/prometheus-rules checks exactly what this host loads.
{ inputs, pkgs }:
[
  (inputs.ghdl.lib.prometheusRules {
    inherit pkgs;
    job = "ghdl";
  })
  (inputs.tsnixcache.lib.prometheusRules {
    inherit pkgs;
    job = "tsnixcache";
  })
  (inputs.ts1p.lib.prometheusRules {
    inherit pkgs;
    job = "ts1p";
  })
  (pkgs.energyd.prometheusRules { job = "energyd"; })
  (pkgs.oci-usage-exporter.prometheusRules { job = "oci-usage"; })
  (pkgs.github-star-feed.prometheusRules { job = "github-star-feed"; })
]

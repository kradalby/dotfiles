# core.giga

Bare metal at Gigahost running IncusOS, so not a flake host. Tailnet name
`core-giga`, incus remote `core-giga`.

The host itself (pools, networks, addresses, instances) is managed with
Terraform, outside this repo. Its recovery keys are in setec under
`incusos/giga/`.

This repo holds only what runs NixOS or watches the host:

- [`gw.giga`](../gw.giga): the gateway VM, routing IPv4 (NAT44) for the
  `internal` and `agent` segments. The host routes IPv6 itself.
- [`headscale.giga`](../headscale.giga): a base VM on the `internal` segment
  that will run headscale.
- `machines/core.oracldn/monitoring.nix`: scrape targets and alerts.

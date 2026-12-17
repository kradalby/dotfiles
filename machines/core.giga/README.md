# core.giga

Bare metal at Gigahost running IncusOS, so not a flake host. Tailnet name
`core-giga`, incus remote `core-giga`.

The host itself (pools, networks, addresses, instances) is managed with
Terraform, outside this repo. Its recovery keys are in setec under
`incusos/giga/`. The guest plan is [`layout.md`](layout.md).

This repo holds only what runs NixOS or watches the host:

- [`gw.giga`](../gw.giga): the gateway VM, routing IPv4 (NAT44) for every
  segment, and the public nginx front door (`proxy.nix`). IncusOS routes IPv6 directly.
  Public services use `wan0` for IPv4 and `wan6` for IPv6. Scope ingress
  rules to those interfaces. Both gateway LANs carry only IPv4 in production.
- [`headscale.giga`](../headscale.giga): a base VM on the `internal` segment
  that will run headscale.
- [`web.giga`](../web.giga): public web apps behind gw's proxy.
- [`dev.giga`](../dev.giga): a second dev box beside dev.ldn.
- [`hermes`](../hermes): the untrusted agent on the `agent` segment.
- `machines/core.oracldn/monitoring.nix`: scrape targets and alerts.

Guests on a segment behind gw import
[`common/incus-vm-giga.nix`](../../common/incus-vm-giga.nix): fixed DHCP
leases, nothing open on the segment, no tailnet routing roles.

## Bringing up a guest

A new guest starts from the stock `images:nixos/unstable` image, which has
no tailscaled and no key that can read our secrets. Do this before merging
the branch that adds the host to `flake.nix`: monitoring derives its targets
from the flake, so core.oracldn pages for a host that is in `main` but not
running. Do not deploy core.oracldn in between.

```sh
in='incus exec core-giga:<guest> --env PATH=/run/current-system/sw/bin --'
```

1. Infrastructure: the guest exists (`incus/`), and anything the README of
   the guest asks for in `tailscale/` is applied.
2. `$in cat /etc/ssh/ssh_host_ed25519_key.pub`: add it to `hosts` in
   `secrets/secrets.nix` as `<name>-giga`, plus the host-specific recipients
   its README lists. `ragenix --rules secrets/secrets.nix -r`, then mint a
   fresh join key: `authkey kradalby -rotate -commit`.
3. First closure through the Incus agent, as in
   [`hermes`](../hermes/README.md#bootstrap) step 4, with the guest's name.
4. Check: `tailscale status` on the guest, `systemctl --failed` empty,
   its `incus` and node scrapes up. Then merge, then deploy core.oracldn.

Later deploys: `nh os switch . --target-host root@<name>-giga`.

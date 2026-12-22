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
  rules to those interfaces. The gateway LANs carry only IPv4 in production.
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
4. Check: `tailscale status` on the guest, `systemctl --failed` empty, and
   its exporters answer over the tailnet (node on `:9100`). Then merge,
   deploy core.oracldn, and check its `incus` and node scrapes are up.

Later deploys: `nh os switch . --target-host root@<name>-giga`.

## ZFS-root guests

A new guest whose state lives on ZFS starts from our own image instead of
`images:nixos/unstable`, and its config imports
[`common/incus-zfs.nix`](../../common/incus-zfs.nix), whose header is the
pool and dataset contract. Existing ext4 guests stay as they are. The
bring-up above is otherwise unchanged, except that each service's
`rpool/data/<svc>` is created before the service first starts, between
steps 2 and 3. A dataset mounted later hides what the service already wrote
on `rpool/root`, and sanoid never covers that.

Import, once per nixpkgs release and again after a change to the image:

```sh
nix build .#incus-zfs-image
incus image import result/metadata.tar.xz result/disk.qcow2 core-giga: --alias nixos-zfs/26.11 --reuse
```

### Smoke test

Run this on core.giga before a guest that matters, such as mail, uses a new
image. Run it as a script from the repo root, `bash -e`, so a failed step
stops it. Every step must print what its comment says. The guest is a
scratch VM with a name of its own, deleted at the end; a failed run leaves
it to inspect.

```sh
vm=core-giga:zfs-smoke-$(date +%s)
in="incus exec $vm --env PATH=/run/current-system/sw/bin --"
agent() { until $in true 2>/dev/null; do sleep 5; done; }

incus launch core-giga:nixos-zfs/26.11 $vm --vm -s local -n internal \
  -c security.secureboot=false -c limits.cpu=2 -c limits.memory=2GiB \
  -d root,size=10GiB
agent
# Prints "nixos".
$in hostname
# rpool ONLINE, about 10G, autoexpand on.
$in zpool list -o name,size,autoexpand,health rpool
# rpool/root on /, rpool/nix on /nix, rpool/data not mounted.
$in zfs list -o name,mountpoint,mounted
# Prints nothing.
$in systemctl --failed --no-legend

# Grow the root disk; the pool follows after a restart.
incus config device set $vm root size=14GiB
incus restart $vm
agent
# Expansion runs after boot, asynchronously: wait until the pool passes 12G.
until [ "$($in zpool list -Hpo size rpool)" -gt $((12 << 30)) ]; do sleep 5; done
$in zpool list -o name,size rpool

# Switch to a minimal guest of the same module, then reboot into it.
sys=$(nix build --no-link --print-out-paths .#incus-zfs-image.smoke)
nix-store --export $(nix-store -qR "$sys") | $in nix-store --import
$in nix-env -p /nix/var/nix/profiles/system --set "$sys"
$in "$sys/bin/switch-to-configuration" boot
incus restart $vm
agent
# Prints "zfs-smoke": the switched system booted from rpool.
$in hostname
$in systemctl --failed --no-legend

incus delete -f $vm
```

If the agent never answers, `incus console $vm` shows the boot on the serial
port. A root pool that did not import stops in the initrd with its error
there, and the emergency shell on that console opens without a password.

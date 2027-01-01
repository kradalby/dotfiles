# core.giga

Bare metal at Gigahost running IncusOS, so not a flake host. Tailnet name
and incus remote: `core-giga`. The host and its guests are managed in the
infrastructure repo (`incus/`). Recovery keys: setec, `incusos/giga/`.

Guests configured here: [`gw.giga`](../gw.giga) (NAT44 router, nginx front
door), [`headscale.giga`](../headscale.giga), [`web.giga`](../web.giga),
[`dev.giga`](../dev.giga), [`deploy.giga`](../deploy.giga), [`ts1p.giga`](../ts1p.giga),
[`storage.giga`](../storage.giga), [`mcp.giga`](../mcp.giga),
[`hermes`](../hermes). Guests behind gw import
[`common/incus-vm-giga.nix`](../../common/incus-vm-giga.nix).

## Bringing up a guest

Do this before merging the branch that adds the host to `flake.nix`:
monitoring takes its targets from the flake, so core.oracldn pages for a
host that is in `main` but not running.

```sh
in='incus exec core-giga:<guest> --env PATH=/run/current-system/sw/bin --'
```

1. The guest exists (infrastructure `incus/`).
2. `$in cat /etc/ssh/ssh_host_ed25519_key.pub`: add as `<name>-giga` to
   `hosts` in `secrets/secrets.nix`, plus the recipients the guest's README
   lists. `ragenix --rules secrets/secrets.nix -r`, then
   `authkey kradalby -rotate -commit`.
3. ZFS guests only: create each `rpool/data/<svc>` now. A dataset mounted
   after the service first ran hides what it already wrote.
4. First closure through the Incus agent, as in
   [`hermes`](../hermes/README.md#bootstrap) step 4.
5. Check `tailscale status`, `systemctl --failed`, node exporter on `:9100`.
   Merge, deploy core.oracldn, check its scrapes.

Later deploys: `nh os switch . --target-host root@<name>-giga`.

## ZFS-root guests

Start from our image and import
[`common/incus-zfs.nix`](../../common/incus-zfs.nix); its header is the
pool and dataset contract. Every guest but gw and hermes is one. The only
imported copy of the image is in core-giga's image store; the same commands
restore it. Import after every change to the image:

```sh
nix build .#incus-zfs-image
incus image import result/metadata.tar.xz result/disk.qcow2 core-giga: --alias nixos-zfs/26.11 --reuse
```

### Smoke test

Run from the repo root with `bash -e` before a guest that matters uses a
new image. A failed run leaves the VM to inspect; `incus console $vm` shows
the boot, and the emergency shell there needs no password.

```sh
vm=core-giga:zfs-smoke-$(date +%s)
in="incus exec $vm --env PATH=/run/current-system/sw/bin --"
agent() { until $in true 2>/dev/null; do sleep 5; done; }

incus launch core-giga:nixos-zfs/26.11 $vm --vm -s local -n internal \
  -c security.secureboot=false -c limits.cpu=2 -c limits.memory=2GiB \
  -d root,size=10GiB
agent
# rpool ONLINE, about 10G; root on /, nix on /nix; no failed units.
$in zpool list -o name,size,autoexpand,health rpool
$in zfs list -o name,mountpoint,mounted
$in systemctl --failed --no-legend

# The pool follows a grown disk, asynchronously after boot.
incus config device set $vm root size=14GiB
incus restart $vm
agent
until [ "$($in zpool list -Hpo size rpool)" -gt $((12 << 30)) ]; do sleep 5; done

# Switch to a minimal guest of the same module and boot it.
sys=$(nix build --no-link --print-out-paths .#incus-zfs-image.smoke)
nix-store --export $(nix-store -qR "$sys") | $in nix-store --import
$in nix-env -p /nix/var/nix/profiles/system --set "$sys"
$in "$sys/bin/switch-to-configuration" boot
incus restart $vm
agent
# Prints "zfs-smoke".
$in hostname
$in systemctl --failed --no-legend

incus delete -f $vm
```

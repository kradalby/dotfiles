# core.giga VM layout

The agreed plan for core.giga's guests: what each is for, where its disk
lives, how it reaches the network, and the order the changes land in.
Sizes, pools and addresses are set in the infrastructure model
(`incus/giga_model/main.tf`) and its address plan (`incus/giga-ipam.md`);
this file says why, and must agree with them.

Three parts, kept apart: [Decided](#decided) is the plan,
[In code](#in-code) is what the two repos implement, [Live](#live) is what
runs.

## Decided

### Guests

| guest (Incus) | host (dotfiles)  | role                                         | pool                    | segment      | host no. | snapshots |
| ------------- | ---------------- | -------------------------------------------- | ----------------------- | ------------ | -------- | --------- |
| `gw`          | `gw.giga`        | NAT44 router, nginx front door               | `local`                 | wan + every  | 1        | no        |
| `headscale`   | `headscale.giga` | the three headscale instances                | `fast`                  | internal     | 16       | yes       |
| `web`         | `web.giga`       | public web apps, `files.kradalby.no`, SQLite | `fast`                  | internal     | 17       | yes       |
| `storage`     | `storage.giga`   | S3 for apps, Jotta proxy                     | `fast` + data `storage` | internal     | 18       | yes       |
| `mail`        | `mail.giga`      | Stalwart, `mail.kradalby.no`                 | `fast`                  | dmz + uplink | 19       | yes       |
| `dev`         | `dev.giga`       | second dev box beside `dev.ldn`              | `scratch`               | internal     | 20       | no        |
| `garnix`      | -                | temporary CI and fleet cache, slot `ci`      | `scratch`               | internal     | 21       | no        |
| `git`         | `git.giga`       | forge, tailnet only                          | `fast`                  | internal     | 22       | yes       |
| `hermes`      | `hermes`         | untrusted agent                              | `fast`                  | agent        | 16       | yes       |

Host number N gives `10.60.<zone>.N` and `2a03:94e0:200d:<zone>::<N in hex>`.
gw is the exception: `.1` on every segment, and its IPv6 is on `wan6`.

- Web apps run on their own VM, not on gw. gw sees every segment, so app
  code stays off it; gw only terminates TLS and proxies.
- web holds state (SQLite apps, files), so it has snapshots and delete
  protection like every stateful guest. Each app brings its own backup.
- dev keeps the deploy and triage agents on `dev.ldn`. It has 48 GiB of RAM
  while the `garnix` guest exists and 64 GiB after it is deleted: dev is the
  slack the host's RAM is balanced with.
- `garnix` stands in for gigabuilder's CI and fleet cache while gigabuilder
  is wiped: 12 vCPU, 24 GiB, 400 GiB, no snapshots. Its slot is reserved; the
  guest is added only once its plan is approved.
- storage's data volume is the Incus volume `storage-data`, 3200 GiB, about
  75% of the `storage` pool, grown in place later. It is attached as device
  `storage`. Pending the owner's approval of the storage peer's design: it
  holds a ZFS pool `storage` mounted at `/storage` in the guest
  (`common/incus-zfs.nix`).
- mail has a 500 GiB root; a separate data volume may replace part of it
  later.
- No Gradient VMs on core.giga.

### Pools

| pool      | disks                                       | survives | holds                 |
| --------- | ------------------------------------------- | -------- | --------------------- |
| `local`   | data partition of the 2 SATA SSDs, mirrored | 1 disk   | host volumes, gw      |
| `fast`    | 2x NVMe mirror                              | 1 disk   | every stateful guest  |
| `storage` | 6x SAS raidz2                               | 2 disks  | storage's data volume |
| `scratch` | 1x NVMe                                     | nothing  | dev, garnix           |

Only one SSD holds ESP and root; IncusOS mirrors the `local` data
partition, not the boot partitions. dev's work is safe only once pushed or
backed up.

Snapshots are an undo on the same pool, not a backup. An instance snapshot
covers the root disk only, so a data volume has its own schedule. Restore
with `--diskonly`; the Storage section of infrastructure `incus/giga.md`
has the details and the limits.

Delete protection does not prevent an outage: a destroy or `-replace` of a
protected guest force-stops it, then Incus refuses the delete and the guest
stays down. To really replace one, clear `security.protection.delete` in its
own in-place apply first.

### Network

- Segments: `internal` (zone 10), `agent` (20) and `dmz` (30). `agent` and
  `dmz` are isolated: internet only, nothing on our /48 or the provider LAN
  over IPv6, and nothing reaches into them. v4 never crosses segments.
- gw NATs every segment out of its own IPv4 and runs nginx
  (`services.vhost`, `common/nginx.nix`) as the front door on 80/443,
  proxying plain HTTP to backends on `internal` from `10.60.10.1`.
- gw's public addresses: IPv4 `185.243.216.95` on `wan0`, IPv6
  `2a03:94e0:200d:f000::1` on `wan6`, a /64 of the routed /48. Proxied
  names point A and AAAA at these.
- The host keeps only `2a03:94e0:200d:1::1` and the on-link
  `2a03:94e0:ffff:185:243:216::95`, the next hop Gigahost routes the /48 to.
  It holds no static IPv4.
- mail is on `dmz`, not `internal`, and talks to the fleet over the tailnet
  only, under a strict ACL. It holds `185.243.216.96` and
  `2a03:94e0:ffff:185:243:216::96` on a NIC on the uplink, as an exact pair
  with reverse DNS on both. This is the one exception to publishing only /48
  addresses.
- Every other guest is a public IPv6 host in the /48 with its own firewall.
- Admin, SSH and metrics stay on the tailnet per
  `docs/conventions/services.md`. The fleet SMTP relay moves to gw, on
  `tailscale0` only.

### Shared proxy on gw

Each proxied name is a `services.vhost` entry in
`machines/gw.giga/proxy.nix`. Every certificate is HTTP-01, so the DNS-edit
token never sits on the router; a name gets its certificate only after its
DNS points at gw.

| name                           | backend                   |
| ------------------------------ | ------------------------- |
| `headscale.sandefjordfiber.no` | `http://10.60.10.16:8081` |
| `headscale.kradalby.no`        | `http://10.60.10.16:8082` |
| `vpn.headscale.net`            | `http://10.60.10.16:8083` |
| web apps                       | `web` at `10.60.10.17`    |

The three headscale names migrate one at a time: move DNS for that name,
add the name to `headscaleCutover` on gw, deploy gw.

80/443 answer only on gw's public addresses: the public IPv4 from anywhere,
including every segment, and the public IPv6 on `wan6`. A Host or SNI gw
does not serve gets no answer. Guests on `agent` and `dmz` therefore reach
gw only as the internet does: the public IPv4 on 80/443, plus ICMP.

### Order of events

Starts from the live state, `v4_step = "swapped"`. Each step is its own
apply or deploy, checked live before the next. No address ever has two
holders.

1. Re-render gw's `network.json` with `dmz` and deploy gw, so its new NIC
   has a config the moment it appears. Import `nixos-zfs/26.11`
   ([README.md](README.md#zfs-root-guests)).
2. First apply. In place: hermes gains delete protection; headscale gains
   it plus the snapshot keys; gw gains delete protection and a `dmz` NIC by
   hotplug; the `guests` ACL gains dmz's host addresses. Created: the `dmz`
   network, web, storage, mail, dev, git and the `storage-data` volume.
   Abort on any replace, stop, root-disk or NIC change on hermes or
   headscale, anything else on gw, or anything not listed. Then check gw's
   `lan-dmz` has `10.60.30.1`, NAT and the forwarded tcp/25 drop.
3. Pool moves, headscale first as the rehearsal, then hermes: stop,
   `incus move --storage fast`, start (infrastructure `incus/giga.md`). Then
   set their `pool` to `fast`; the plan must show no change. Never
   `-replace` either.
4. New guests get their configs by the
   [bring-up](README.md#bringing-up-a-guest).
5. mail takes pair B (`v4_step = "mail"`, infrastructure
   `incus/giga-move.txt`), once mail.giga's config is deployed over the
   tailnet. Then its PTR.

Back from `mail` is `swapped`, which detaches mail's `wan`; check both B
addresses are gone first. The earlier steps, `host` and `released`, are
rollback only: they put gw on `.96`, which takes effect only with a gw
deploy, and `host` gives `.95` back to the host.

mail must be live before 2027-01-03.

## In code

- dotfiles: `machines/gw.giga` (front door, no names listed yet),
  `machines/headscale.giga` (base VM, no headscale yet), `machines/web.giga`,
  `machines/dev.giga`, `common/incus-vm-giga.nix`, `checks/vhost`.
- infrastructure: per-guest pools, data volumes, mail's `wan` NIC
  (attached at `v4_step = "mail"`), the `dmz` segment and the address plan
  above.
- Not yet anywhere: NixOS configs for storage, mail and git; headscale
  itself; the `garnix` guest.

## Live

- core.giga runs IncusOS in `production` at `v4_step = "swapped"`: gw
  holds `185.243.216.95` on `wan0` and `2a03:94e0:200d:f000::1` on `wan6`.
- gw.giga, headscale.giga and hermes run on `local`.

## Assumptions to verify

Not decisions: facts the plan relies on and open items, each checked before
mail or the name in question depends on it.

- Port 25 is not filtered, outbound or inbound, on a dedicated server. The
  terms block 25/465 on virtual servers and may impose a waiting period.
- The provider LAN does not bind IPs to MACs. gw on `.95` works with its own
  MAC; mail's MAC needs its own check.
- Reverse DNS is self-service through the API for both addresses of
  mail's pair.
- Without a static IPv4 the host's rack interface still asks DHCPv4, so in
  theory it could lease a public v4 again. Unverified; owned by the
  host-network work.
- headscale's embedded DERP answers STUN on UDP 3478, which gw does not
  carry. Decide where STUN lives before moving a headscale name.
- mail has two default routes once `wan` is attached (dmz and pair B), and
  its acceptance tests on that NIC are not written. The mail peer owns
  both.

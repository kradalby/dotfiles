# core.giga VM layout

The plan for which guests run on core.giga, how big they are, which pool
holds them and how they reach the network. The Terraform model in
`~/git/infrastructure/incus/giga_model/main.tf` is the source of truth for
what exists; this file is the plan it is moving towards. Addresses follow
`incus/giga-ipam.md`.

Status: **draft**. Rows marked _agreed_ were decided with kradalby; the rest
is proposed.

## Guests

| guest (Incus) | host (dotfiles)  | role                                             | CPU | RAM    | disk                      | pool               | segment           | host no. |
| ------------- | ---------------- | ------------------------------------------------ | --- | ------ | ------------------------- | ------------------ | ----------------- | -------- |
| `gw`          | `gw.giga`        | NAT router, nginx front door for the shared IPv4 | 2   | 2 GiB  | 16 GiB                    | `local`            | wan + all         | 1        |
| `headscale`   | `headscale.giga` | headscale instances                              | 2   | 2 GiB  | 16 GiB                    | `fast`             | internal          | 16       |
| `web`         | `web.giga`       | public web apps (asparges, kra page)             | 4   | 4 GiB  | 32 GiB                    | `fast`             | internal          | 17       |
| `storage`     | `storage.giga`   | S3 for apps, Jotta proxy                         | 4   | 8 GiB  | 32 GiB root + data volume | `fast` + `storage` | internal          | 18       |
| `mail`        | `mail.giga`      | Stalwart                                         | 4   | 8 GiB  | 200 GiB                   | `fast`             | uplink + internal | 19       |
| `dev`         | `dev.giga`       | second dev box beside `dev.ldn`                  | 64  | 64 GiB | 1 TiB                     | `scratch`          | internal          | 20       |
| `ci`          | `ci.giga`        | reserved; CI is expected to live on gigabuilder  | -   | -      | -                         | -                  | internal          | 21       |
| `git`         | `git.giga`       | forge, maybe                                     | 2   | 4 GiB  | 32 GiB                    | `fast`             | internal          | 22       |
| `hermes`      | `hermes`         | untrusted agent                                  | 4   | 8 GiB  | 50 GiB                    | `fast`             | agent             | 16       |

Host number N gives `10.60.<zone>.N` and `2a03:94e0:200d:<zone>::<N in hex>`.

Agreed:

- Web apps run on their own VM, not on gw. gw sees every segment, so app
  code stays off it; gw only terminates TLS and proxies.
- gw stays on `local`; every other guest is on `fast`; dev is on `scratch`.
  `headscale` and `hermes` therefore move off `local`.
- dev is 64 CPU / 64 GiB / 1 TiB and is a second dev box. `dev.ldn` keeps the
  deploy and triage agents.
- The storage guest's data volume takes the `storage` pool.
- The binary cache belongs on gigabuilder, and the CI server follows it.
  The `ci` slot is reserved but probably unused.
- web and dev share `internal` with the other trusted guests; no new segment.
- `headscale` is empty, so it is rebuilt on `fast`. `hermes` holds state and
  is moved with `incus move`.
- Assume Gigahost needs nothing from us (see the TODO list at the end).
- The shared model files in the infrastructure repo are edited from one
  worktree owned by this work package; peers supply values.

## Pools

| pool      | disks                                   | survives | holds                |
| --------- | --------------------------------------- | -------- | -------------------- |
| `local`   | 2x SATA SSD mirror, also the boot disks | 1 disk   | host volumes, gw     |
| `fast`    | 2x NVMe mirror                          | 1 disk   | every stateful guest |
| `storage` | 6x SAS raidz2                           | 2 disks  | storage data volume  |
| `scratch` | 1x NVMe                                 | nothing  | dev                  |

dev sits on the pool with no redundancy: its work must be pushed or backed up
elsewhere to count as safe.

Snapshots are an undo button on the same pool, not a backup (see
`snapshots.md` from the incus-snapshots work). Stateful guests get the model's
`snapshots` flag and delete protection. An instance snapshot covers the root
disk only, so a data volume needs its own schedule.

## RAM

Guests total about 96 GiB before git. The host keeps the remainder for
itself and the ZFS cache, which the raidz2 pool leans on. Any new guest has to
fit in that remainder or take from dev.

## Network

- **Shared IPv4** `185.243.216.96` is gw's WAN. gw NATs every segment and
  runs nginx (`services.vhost`, `common/nginx.nix`) as the
  front door on 80/443, proxying by plain HTTP to backends on `internal`.
  gw opens 80/443 on every interface: public IPv6 for its published address
  arrives on `internal`, and guests reach the shared IPv4 from their segment.
- **Second IPv4** `185.243.216.95` is the host's today (`host_v4`). After the
  host goes v6-only it moves to `mail`, which attaches straight to the uplink
  and keeps a second NIC on `internal`.
- **IPv6**: every guest is a public host in the routed /48 with its own
  firewall. Publish only /48 addresses, never the on-link range. That holds
  for mail too.
- Admin, SSH and metrics stay on the tailnet per `docs/conventions/services.md`.

## Missing in the Terraform model

1. A pool per guest (everything uses `local` today).
2. Extra data volumes on a guest.
3. A guest NIC on the uplink with a pinned MAC and its own public IPv4.

## Order of events

1. gw NixOS prep: static `2a03:94e0:200d:10::2` on `internal`, proxy ports.
2. Cutover step 1: `stage = "production"` with `host_v4 = true`. Proves
   `.96` on gw's MAC, which also shows whether Gigahost filters by MAC.
3. Cutover step 2: `host_v4 = false` once v6-only management holds.
4. `.95` is free. A separate switch (`guest_v4`) attaches `mail` to the
   uplink, so a rolled-back step 3 can never leave two holders of the
   address. Then repoint its PTR.

Guests on `internal` only (web, storage, dev, headscale) do not wait for
steps 3 and 4.

## Shared proxy on gw

Each proxied name is a `services.vhost` entry in gw's own config
(`machines/gw.giga/proxy.nix`). Known consumers:

| name                           | backend                   |
| ------------------------------ | ------------------------- |
| `headscale.sandefjordfiber.no` | `http://10.60.10.16:8081` |
| `headscale.kradalby.no`        | `http://10.60.10.16:8082` |
| `vpn.headscale.net`            | `http://10.60.10.16:8083` |
| web apps                       | `web` at `10.60.10.17`    |

gw proxies over IPv4 from `10.60.10.1`, so a backend allows that one source.
Public names point at `185.243.216.96` and `2a03:94e0:200d:10::2`; both
families terminate on gw. headscale needs long timeouts, no buffering and a
blocked `/metrics`; `modules/vhost.nix` has options for both.

Every certificate on gw is HTTP-01, so the DNS-edit token never sits on the
router. The cost: a name gets its certificate only after its DNS points at
gw, so each migrated site is briefly without a valid one.

## Open

- headscale's embedded DERP needs STUN on UDP 3478, which nginx cannot carry
  and three instances cannot share on one IPv4. No instance runs DERP yet;
  settle it before the kradalby migration.
- gw holds `2a03:94e0:200d:10::2` as a DHCPv6 lease, which is enough for the
  proxy. Making it static and adding the WAN IPv6 from the cutover checklist
  needs `address6` in the rendered `network.json` and a choice of which
  IPv6 default route gw uses.

## TODO: unverified Gigahost assumptions

The plan assumes all three are fine. Verify before mail depends on them.

- Port 25 is not filtered, outbound or inbound, on a dedicated server. The
  terms block 25/465 on virtual servers and may impose a waiting period.
- The provider LAN does not bind IPs to MACs. Cutover step 1 shows this.
- Reverse DNS for the /48 can be delegated to us. IPv4 PTR is self-service
  through the API; `.95` still carries the old `terra.fap.no` name.

Fallback if the /48 has no reverse DNS: mail runs IPv4-only until it does.

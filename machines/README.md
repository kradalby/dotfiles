# Hosts

| Host                               | Site, hypervisor      | Tier          | Tailnet tags (without backup tags)                      | Role                              | Level to deploy it |
| ---------------------------------- | --------------------- | ------------- | ------------------------------------------------------- | --------------------------------- | ------------------ |
| [`ts1p.giga`](ts1p.giga)           | Gigahost, core.giga   | 0 root        | `vault`                                                 | setec and tsjit                   | `admin`            |
| [`ts1p.ldn`](ts1p.ldn)             | Leiden, core.ldn      | 0 root        | `vault`                                                 | standby setec                     | `admin`            |
| [`core.giga`](core.giga)           | Gigahost, bare metal  | 0 hypervisor  | `incus`, `server`                                       | IncusOS, not in the flake         | `tofu` and `admin` |
| core.ldn                           | Leiden, bare metal    | 0 hypervisor  | `incus`, `server`                                       | IncusOS, not in the flake         | `tofu` and `admin` |
| [`mcp.giga`](mcp.giga)             | Gigahost, core.giga   | broker        | `mcphub`, `vault`                                       | MCPHub and its credentials        | `deploy-hub`       |
| [`core.oracldn`](core.oracldn)     | Oracle London         | 1 monitor     | `cache-pusher`, `exit`, `monitoring`, `server`          | Prometheus, Alertmanager, Grafana | `deploy`           |
| [`core.tjoda`](core.tjoda)         | Tjoda, bare metal     | 1 fleet power | `egress-norway`, `exit`, `gateway`, `server`, `storage` | storage, garage, backups          | `deploy`           |
| [`storage.ldn`](storage.ldn)       | Leiden, core.ldn      | 1 fleet power | `exit`, `gateway`, `server`, `storage`                  | storage, backups                  | `deploy`           |
| [`storage.giga`](storage.giga)     | Gigahost, core.giga   | 1 fleet power | `server`                                                | offsite restic server             | `deploy`           |
| [`mail.giga`](mail.giga)           | Gigahost, core.giga   | 1 fleet power | `mail`                                                  | Stalwart mail                     | `deploy`           |
| [`gw.giga`](gw.giga)               | Gigahost, core.giga   | 1 fleet power | `exit`, `relay`, `server`, `smtp`                       | router and public front           | `deploy`           |
| [`headscale.giga`](headscale.giga) | Gigahost, core.giga   | 1 fleet power | `server`                                                | headscale servers                 | `deploy`           |
| [`dev.oracfurt`](dev.oracfurt)     | Oracle Frankfurt      | 1 internal    | `exit`, `garnix-builder`, `server`                      | atuin, cook, arm builds           | `deploy`           |
| [`web.giga`](web.giga)             | Gigahost, core.giga   | 2 service     | `server`                                                | public web apps                   | `deploy`           |
| [`home.ldn`](home.ldn)             | Leiden, core.ldn      | 2 service     | `exit`, `gateway`, `homeauto`, `server`                 | home automation                   | `deploy`           |
| [`storage.bassan`](storage.bassan) | Bassan, bare metal    | 2 service     | `server`, `storage`                                     | encrypted offsite mirror          | `deploy`           |
| [`rpisc`](rpisc)                   | moves, Raspberry Pi   | 2 service     | none                                                    | spare Pi, serves nothing          | none, krair only   |
| [`rpi5.ldn`](rpi5.ldn)             | Leiden, Raspberry Pi  | 2 service     | `server`                                                | parked, not in the flake          | none               |
| [`dev.ldn`](dev.ldn)               | Leiden, core.ldn      | 3 pool        | `dev`                                                   | dev box with agents               | `deploy`           |
| [`dev.giga`](dev.giga)             | Gigahost, core.giga   | 3 pool        | `dev`                                                   | dev box with agents               | `deploy`           |
| [`hermes`](hermes)                 | Gigahost, core.giga   | 3 pool        | `assistant`                                             | assistant that reads the web      | `deploy`           |
| [`gigabuilder`](gigabuilder)       | Gigahost, bare metal  | 3 pool        | `builder`, `incus`, `server`, `smtp`                    | builder, binary cache, mail relay | `deploy`           |
| [`garnix`](garnix)                 | Gigahost, gigabuilder | 3 pool        | `garnix`, `server`                                      | CI                                | `deploy`           |
| [`krair`](krair)                   | laptop                | owner         | none                                                    | owner's Mac, repair path          | none, itself       |
| [`kratail2`](kratail2)             | laptop                | work          | none                                                    | work Mac                          | none, itself       |
| [`kradalby-llm`](kradalby-llm)     | work VM               | work          | `rex`                                                   | work agents, Home Manager only    | none, itself       |
| [`kristine-air`](kristine-air)     | laptop                | family        | none                                                    | family Mac                        | `deploy`           |

## Tiers and levels

- deploy.giga deploys, after an approval of the level in the last column. krair needs
  no level: it is the repair path.
- Tiers 0, 1, 2 and the broker: in from the owner's devices, and from deploy.giga
  with a level. core.oracldn reads metrics everywhere.
- deploy.giga: in from the owner's devices, Rex apps and the work Mac. Never from
  the pool.
- Tier 3: no level gives it root SSH on another host.

A level is asked for in tsjit, on the host that uses it, and ends by itself.

| Level           | Asked for on                   | Opens                                                      |
| --------------- | ------------------------------ | ---------------------------------------------------------- |
| `deploy`        | deploy.giga                    | root on every host with this level above                   |
| `deploy-hub`    | deploy.giga                    | root on mcp.giga                                           |
| `admin`         | deploy.giga                    | root on the vault hosts, so setec and tsjit; the Incus API |
| `tofu`          | deploy.giga                    | every provider credential and the tofu state               |
| `secrets-write` | deploy.giga, krair, dev boxes  | writing setec secrets; on a dev box only its own list      |
| `elevated`      | krair, dev boxes, hermes       | the MCP groups that write, a different set per host        |
| `github-write`  | dev boxes, hermes              | writing to GitHub through MCPHub                           |
| `mail-send`     | hermes                         | sending and changing the owner's mail                      |
| `kvm`           | deploy.giga, dev boxes, hermes | every KVM, hypervisor consoles included                    |

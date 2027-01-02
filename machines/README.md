# Hosts

| Host                               | Site, hypervisor     | Tier          | Tailnet tags (without backup tags)                      | Role                              | Level to deploy it |
| ---------------------------------- | -------------------- | ------------- | ------------------------------------------------------- | --------------------------------- | ------------------ |
| [`ts1p.giga`](ts1p.giga)           | Gigahost, core.giga  | 0 root        | `vault`                                                 | setec and tsjit                   | `admin`            |
| [`ts1p.ldn`](ts1p.ldn)             | Leiden, core.ldn     | 0 root        | `vault`                                                 | second setec                      | `admin`            |
| [`core.giga`](core.giga)           | Gigahost, bare metal | 0 hypervisor  | `incus`, `server`                                       | IncusOS, not in the flake         | tofu               |
| core.ldn                           | Leiden, bare metal   | 0 hypervisor  | `incus`, `server`                                       | IncusOS, not in the flake         | tofu               |
| [`mcp.giga`](mcp.giga)             | Gigahost, core.giga  | broker        | `vault`, `mcphub`                                       | MCPHub and its credentials        | `deploy-hub`       |
| [`deploy.giga`](deploy.giga)       | Gigahost, core.giga  | deploy        | `deploy`                                                | deploys the fleet, applies tofu   | itself, or krair   |
| [`core.oracldn`](core.oracldn)     | Oracle London        | 1 monitor     | `cache-pusher`, `exit`, `monitoring`, `server`          | Prometheus, Alertmanager, Grafana | `deploy`           |
| [`core.tjoda`](core.tjoda)         | Tjoda, bare metal    | 1 fleet power | `egress-norway`, `exit`, `gateway`, `server`, `storage` | storage, garage, backups          | `deploy`           |
| [`storage.ldn`](storage.ldn)       | Leiden, core.ldn     | 1 fleet power | `exit`, `gateway`, `server`, `storage`                  | storage, backups                  | `deploy`           |
| [`storage.giga`](storage.giga)     | Gigahost, core.giga  | 1 fleet power | `server`                                                | offsite restic server             | `deploy`           |
| [`mail.giga`](mail.giga)           | Gigahost, core.giga  | 1 fleet power | `mail`                                                  | Stalwart mail                     | `deploy`           |
| [`gw.giga`](gw.giga)               | Gigahost, core.giga  | 1 fleet power | `exit`, `relay`, `server`, `smtp`                       | router and public front           | `deploy`           |
| [`headscale.giga`](headscale.giga) | Gigahost, core.giga  | 1 fleet power | `server`                                                | headscale servers                 | `deploy`           |
| [`dev.oracfurt`](dev.oracfurt)     | Oracle Frankfurt     | 1 internal    | `dev`, `exit`, `garnix-builder`, `server`               | identity provider, atuin, cook    | `deploy`           |
| [`web.giga`](web.giga)             | Gigahost, core.giga  | 2 service     | `server`                                                | public web apps                   | `deploy`           |
| [`home.ldn`](home.ldn)             | Leiden, core.ldn     | 2 service     | `exit`, `gateway`, `homeauto`, `server`                 | home automation                   | `deploy`           |
| [`storage.bassan`](storage.bassan) | Bassan, bare metal   | 2 service     | `server`, `storage`                                     | encrypted offsite mirror          | `deploy`           |
| [`rpisc`](rpisc)                   | moves, Raspberry Pi  | 2 service     | none seen on the tailnet                                | Pi on Wi-Fi, serves nothing yet   | `deploy`           |
| [`dev.ldn`](dev.ldn)               | Leiden, core.ldn     | 3 pool        | `deployer`, `dev`, `server`                             | dev box with agents               | `deploy`           |
| [`dev.giga`](dev.giga)             | Gigahost, core.giga  | 3 pool        | `dev`, `server`                                         | dev box with agents               | `deploy`           |
| [`hermes`](hermes)                 | Gigahost, core.giga  | 3 pool        | `assistant`                                             | assistant that reads the web      | `deploy`           |
| [`gigabuilder`](gigabuilder)       | Gigahost, bare metal | 3 pool        | `builder`, `incus`, `server`, `smtp`                    | builder, binary cache, mail relay | `deploy`           |
| [`garnix`](garnix)                 | gigabuilder guest    | 3 pool        | `garnix`, `server`                                      | CI                                | `deploy`           |

## Rules

- A host never enters one of a lower tier number without a person's approval.
- Nothing enters `deploy.giga` but the owner, the work Mac as `kradalby`, and the
  owner's Rex apps.
- `deploy.giga` enters the dev boxes through Rex, as `kradalby`. They never enter it.
- A level is asked for on the box that uses it, in tsjit, and ends by itself.

## Levels of `deploy.giga`

| Level           | Opens                                                                      |
| --------------- | -------------------------------------------------------------------------- |
| `deploy`        | root on every host that says so above, and the deploy user of kristine-air |
| `deploy-hub`    | root on `mcp.giga`                                                         |
| `admin`         | root on the vault hosts, which controls setec and tsjit; the Incus API     |
| `tofu`          | every provider credential and the tofu state                               |
| `secrets-write` | write and activate setec secrets, read none                                |
| `kvm`           | the KVMs: keyboard, screen and power                                       |

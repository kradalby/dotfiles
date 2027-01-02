# deploy.giga

VM on [`core-giga`](../core.giga). The fleet is deployed and tofu is applied from
here, by agents, after an approval in tsjit. It runs nothing else.

The standing agents are `dotfiles:deploy`, `dotfiles:triage` and `infra`, tabs of the
Rex session `dotfiles`. `ac-standing.timer` opens a missing one within a minute, once
Claude is logged in and the repos are cloned. No ac-web: what reaches it on the dev
boxes must not start agents here.

Rights are in the tailnet policy, under `tag:deploy` (infrastructure
`tailscale/policy.hujson`): with no level it reads metrics, build logs and its own
GitHub token. The owner, the work Mac as `kradalby` and the Rex apps may enter.
No other host may.

It enters `dev.ldn` and `dev.giga` through Rex, as `kradalby`, with no level: triage
hands work to `dotfiles:sessions` on each box and reads its answer. Their port is 7298,
which admits this box by its tag. What it reads there is not trusted, see
[`agents.md`](agents.md).

`~/Sync` is the other way in for data: Syncthing shares it with the dev boxes, which
can write to it. Syncthing here dials out, so no other box needs a port on it.

## Bootstrap

The guest first: [Bringing up a guest](../core.giga/README.md#bringing-up-a-guest).
Its host key goes in a list of its own in `secrets/secrets.nix`, not in `hosts`.

Secrets, before the first closure:

| File                             | What                                                     |
| -------------------------------- | -------------------------------------------------------- |
| `deploy-giga-tskey.age`          | `tofu output -raw deploy_giga_authkey` in infrastructure |
| `restic-deploy-giga-token.age`   | new random password                                      |
| setec `github/deploy-giga/token` | fine-grained: `dotfiles`, `infrastructure`               |

After the first boot, as `kradalby`. Each login is made here, never copied:

1. `ssh-keygen -t ed25519`, then register the public key at GitHub as a signing key
   and add it to `allowed_signers` in `home/default.nix`.
2. `claude` and `/login`; `codex login --device-auth`.
3. Clone `dotfiles` and `infrastructure` into `~/git`; `direnv allow` each.
4. `incus remote generate-certificate`. `~/.config/incus/client.crt` goes to
   `incus/certs/deploy-giga.crt` in infrastructure. After that apply, under level
   `admin`, `incus remote add core-giga https://core-giga.dalby.ts.net:8443`, and the
   same for `core-ldn` as `ldn`, and for `gigabuilder`. Each shows a fingerprint:
   compare it with the one krair has. tofu cannot plan `incus/` before this.
5. `restic-tjoda init`, `restic-ldn init`, `restic-jotta init` as root. Run each
   `restic-backups-<site>` once and restore one file from each.
6. `curl -sI http://127.0.0.1:8384/ | grep -i syncthing-id`: the Syncthing
   device ID. Put it in `metadata/syncthing.nix`, then deploy the peers:
   core.tjoda, storage.ldn, dev.oracfurt, dev.ldn and the Macs. Each refuses this box until then.

## Repair

It is not needed to repair itself or the fleet. From krair:

- `ssh root@deploy-giga`, or `incus exec core-giga:deploy` without the tailnet.
- Deploy any host, this one included, with
  `rnb gigabuilder -- nh os switch . --target-host root@<host>`.

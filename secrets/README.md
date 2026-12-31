# Secrets

[`secrets.nix`](secrets.nix) says who can open each `.age` file. Every host and
person has a post-quantum age key (`age1pq1…`), public half in `pq/<name>.pub`.
SSH keys are for login only: this repo is public, and a file locked with one can
be stored now and opened by a quantum computer later. `checks.secrets-pq` fails
on any SSH recipient and on a file that was not rekeyed.

| Key      | Private half                                                   |
| -------- | -------------------------------------------------------------- |
| Host     | `/etc/age/host-pq.key`, made at first boot or activation       |
| kradalby | 1Password document `age-pq-kradalby`, the only copy that edits |

## Change a secret

From the repo root. The name has no `secrets/` prefix:

```sh
printf %s "$value" | AGENIX_RULES=secrets/secrets.nix agenix -e <name>.age
```

Piped input replaces the secret and needs no private key.

## Add a host

Before its first deploy, or that deploy cannot open its secrets.

1. Our images make the key at first boot. `age-update-key <host>` stores the
   public half in `pq/`. On any other image, make it first, as root:

   ```sh
   umask 077; mkdir -p -m 755 /etc/age
   nix --extra-experimental-features 'nix-command flakes' shell nixpkgs#age -c sh -c '
     age-keygen -pq -o /etc/age/host-pq.key && age-keygen -y /etc/age/host-pq.key >/etc/age/host-pq.pub'
   chmod 644 /etc/age/host-pq.pub
   ```

2. `<name> = pq "<name>";` in `hosts` in `secrets.nix`, and in the rules of the
   secrets it needs. An untrusted host gets its own list, never `hosts`.
3. `git add secrets/pq`, `age-rekey`, commit, deploy.

## Rekey

`age-rekey` re-encrypts everything to the current rules, `age-rekey <name>.age…`
only those. It needs the `op` CLI signed in as kradalby.

## Lost or leaked host key

A host that lost only its key fails activation on purpose. Delete
`/etc/age/host-pq.pub` there, run `/run/current-system/activate`, then
`age-update-key <host>`, `age-rekey`, deploy. After a leak also replace the secret
values: the old key opens every version in git history.

## Move to a newer key type

Add the new key beside the old one on each host and in `age.identityPaths`
(`common/age-pq.nix`), replace the files in `pq/`, `age-rekey`, deploy, then
remove the old key. Change the prefix in `checks/secrets-pq.nix` with it.

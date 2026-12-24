# mail.giga

Mail VM on [`core-giga`](../core.giga), running [Stalwart](https://stalw.art).
Server name `mail.kradalby.no`; pilot domain `headscale.no`. Hours of
downtime are fine; lost mail is not.

Stalwart 1.3.2 is built from source as the community edition
(`pkgs/overlays/stalwart.nix`), with the NixOS module from a pinned nixpkgs
PR. Bump the `mail` tack group on its own, never in a fleet-wide update.

## Reaching it

- Tailnet: `mail-giga` (`tag:mail`). `ssh root@mail-giga`.
- Admin, IMAP and submission: Tailscale Service `svc:stalwart`,
  `stalwart.<tailnet>.ts.net`. TUN mode, so Stalwart sees the
  client's address; `stalwart-tailscale` puts the service addresses on `lo`
  and renews the certificate daily. Recovery admin `admin`, password in
  `secrets/stalwart-admin.age`.
- Public: `wan`, `185.243.216.96` and `2a03:94e0:ffff:185:243:216:0:96`.
  `dmz` is gw.giga's NAT and never sends mail (TCP 25 is dropped there).

## Switches

Set in `default.nix`, declared in `network.nix`:

- `mail.publicListeners`: 443, 465 and 993 on `wan`. The certificate needs 443.
- `mail.inboundSmtp`: 25 on `wan`, only with `publicListeners`.

## First deploy

1. `rpool/data/stalwart` exists with mountpoint `/var/lib/stalwart`
   (see [core.giga](../core.giga/README.md#bringing-up-a-guest)).
2. `secrets/stalwart-admin.age` and `secrets/stalwart-people.age` exist for
   `u ++ mail`.
3. `svc:stalwart` exists in the infrastructure repo, with `tag:mail` as its
   auto-approver.
4. `nh os switch . --target-host root@mail-giga`.
5. `systemctl status stalwart stalwart-provision stalwart-tailscale`,
   then `systemctl restart stalwart`: listener changes bind only on start.
6. Log in as `admin`, create your own admin account, and limit its
   password to the tailnet: `allowedIps` `100.64.0.0/10` and
   `fd7a:115c:a1e0::/48`. Use that account from then on.

## People

Users, groups and lists are declared in `secrets/stalwart-people.age`, one JSON
operation per line, groups before users. `stalwart-provision` applies it on
every deploy that changes it and on every Stalwart start.

```json
{"@type":"upsert","object":"Account","matchOn":["name","domainId"],"value":{"staff":{"@type":"Group","name":"staff","domainId":"#pilot"}}}
{"@type":"upsert","object":"Account","matchOn":["name","domainId"],"value":{"alice":{"@type":"User","name":"alice","domainId":"#pilot","memberGroupIds":{"#staff":true},"aliases":{"0":{"name":"al","domainId":"#pilot"}}}}}
{"@type":"upsert","object":"MailingList","matchOn":["name","domainId"],"value":{"all":{"name":"all","domainId":"#pilot","recipients":{"alice@headscale.no":true}}}}
```

- Lists are objects with number keys and sets are objects with `true`, as
  `stalwart-cli get` prints them.
- Never write `credentials`, `reconcile` or `destroy`: the first resets
  passwords on every apply, the others delete mailboxes at once. The unit
  refuses a file that holds them.
- Only written fields change, and a written list replaces the live one:
  an alias added by hand is lost if the file sets `aliases`.
- Removing a line removes nothing. Delete the account by hand in `/admin`.
- A new user has no password. Set it once in `/admin`, or on the host, with
  the environment from [Public side](#public-side):

```sh
stalwart-cli query Account --json | jq -r '.id + " " + .emailAddress'
stalwart-cli update Account <id> --field 'credentials={"0":{"@type":"Password","secret":"<password>"}}'
```

## Public side

- Certificate: Stalwart orders and renews it from Let's Encrypt (TLS-ALPN-01).
  `journalctl -u stalwart | grep ACME` shows the orders.
- Web login, `/admin` too: only on `https://mail.kradalby.no`. An account
  limited to the tailnet logs in there from a machine that resolves the name
  to the address of `svc:stalwart`.
- The recovery admin also answers here, from any address, behind a random
  password. See the TODO at `admin` in `stalwart.nix`.
- Thunderbird and Outlook find the settings through `autoconfig` and
  `autodiscover` CNAMEs. Apple Mail does not: enter `mail.kradalby.no`, IMAP
  993 and SMTP 465, both with TLS, and the full address as the username.
- DNS is kept by hand in the infrastructure repo. Stalwart makes the DKIM keys
  once and does not rotate them. All records it wants, public keys included:

```sh
STALWART_URL=http://[::1]:8080 STALWART_USER=admin \
  STALWART_PASSWORD=$(cat /run/agenix/stalwart-admin) \
  stalwart-cli query Domain --where name=headscale.no --fields dnsZoneFile --json |
  jq -r .dnsZoneFile
```

Do not publish it whole: the CAA records stop every other certificate for the
domain, and `mta-sts` is not on our certificate.

## Storage

`/var/lib/stalwart` is the `rpool/data/stalwart` mount; Stalwart does not
start without it.

- Undo: sanoid keeps 48 hourly snapshots of the dataset.
- Backup: restic copies the newest snapshot at ten past every hour to tjoda,
  ldn and jotta. Kept: hourly for 2 days, daily for 30, weekly for 90. The
  prune is weekly, so the oldest goes up to a week later.

A new repository needs `restic-<site> init` once. Before the ldn one,
storage.ldn must run a config that excludes it from its own Jotta backup.

## Restore

Any site works; the path names the site. The hand-made snapshot is the way
back.

```sh
systemctl stop restic-backups-{tjoda,ldn,jotta}.timer stalwart
zfs snapshot rpool/data/stalwart@before-restore
restic-tjoda snapshots
restic-tjoda restore latest:/run/backup/tjoda/stalwart --target /var/lib/stalwart --delete
systemctl start stalwart
```

Check the mail, then:

```sh
zfs destroy rpool/data/stalwart@before-restore
systemctl start restic-backups-{tjoda,ldn,jotta}.timer
```

Prove a restore from each site before any real domain moves.

## Test

`nix build .#checks.x86_64-linux.mail-giga` boots this host's network,
storage and Stalwart modules: the store needs the dataset, the public ports
follow the switches, TCP 25 never leaves through `dmz`, a tailnet-only admin
cannot log in from `wan`, a test CA issues the public certificate, port 25
relays nothing, outbound mail is DKIM-signed, and a deleted store comes back
from restic with its mail.

The people file adds and adopts accounts; it never removes one or resets its
password.

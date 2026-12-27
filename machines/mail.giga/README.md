# mail.giga

Mail VM on [`core-giga`](../core.giga), running [Stalwart](https://stalw.art).
Server name `mail.kradalby.no`; pilot domain `headscale.no`. Hours of
downtime are fine; lost mail is not.

Stalwart 1.3.2 is built from source with the Enterprise code
(`pkgs/overlays/stalwart.nix`), with the NixOS module from a pinned nixpkgs
PR. Bump the `mail` tack group on its own, never in a fleet-wide update.

The licence key in `secrets/stalwart-license.age` must be for `kradalby.no`.
Without a valid key Stalwart runs as the community edition and logs why.
Restart `stalwart` after a new key. A store made without the Enterprise code
does not open with it, or the reverse.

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
- `mail.gigahostRelay`, declared in `relay.nix`: see
  [Relay for the big providers](#relay-for-the-big-providers).

## First deploy

1. The key is in setec as `stalwart/giga/zfs-key`, and `rpool/data/stalwart`
   exists, encrypted with it (command in
   [`zfs-setec.nix`](../../modules/zfs-setec.nix)). The infrastructure repo
   grants `tag:mail` that one secret.
2. `secrets/stalwart-admin.age` exists for `u ++ mail`.
3. `svc:stalwart` exists in the infrastructure repo, with `tag:mail` as its
   auto-approver.
4. `nh os switch . --target-host root@mail-giga`.
5. `systemctl status stalwart stalwart-provision stalwart-tailscale`,
   then `systemctl restart stalwart`: listener changes bind only on start.
6. Log in as `admin`, create your own admin account, and limit its
   password to the tailnet: `allowedIps` `100.64.0.0/10` and
   `fd7a:115c:a1e0::/48`. Use that account from then on.

Accounts, aliases and lists are runtime data: they live in Stalwart and its
backups, never in Nix.

## Public side

- Certificate: Stalwart orders and renews it from Let's Encrypt (TLS-ALPN-01).
  `journalctl -u stalwart | grep ACME` shows the orders.
- Web login, `/admin` too: only on `https://mail.kradalby.no`. An account
  limited to the tailnet logs in there from a machine that resolves the name
  to the address of `svc:stalwart`.
- The recovery admin also answers here, from any address, behind a random
  password. See the TODO at `admin` in `stalwart.nix`.
- Thunderbird finds the settings through the `autoconfig` CNAME. Outlook and
  Apple devices use `autodiscover` with the account type Microsoft Exchange:
  mail, calendars and contacts in one account. On macOS choose Configure
  Manually, not Sign In with Microsoft. With 2FA, use an app password.
- DNS is kept by hand in the infrastructure repo. Stalwart makes the DKIM keys
  once and does not rotate them.
- Only the RSA keys sign: receivers do not check Ed25519 reliably. The Ed25519
  keys are set to stage `retiring` in `/admin`; `active` turns one on again. Do
  not change a domain's DKIM management meanwhile: Stalwart would make a new
  Ed25519 key that is not in DNS.
- All records Stalwart wants, public keys included:

```sh
STALWART_URL=http://[::1]:8080 STALWART_USER=admin \
  STALWART_PASSWORD=$(cat /run/agenix/stalwart-admin) \
  stalwart-cli query Domain --where name=headscale.no --fields dnsZoneFile --json |
  jq -r .dnsZoneFile
```

Do not publish it whole: the CAA records stop every other certificate for the
domain, and `mta-sts` is not on our certificate.

## Moving a domain

`dalby.cc`, `kradalby.no` and `fap.no` come from Proton. Each is one line in
`stalwart.nix`, `moving "<domain>" false`, and its DNS is in `dns/` of the
infrastructure repo. While it is `false`:

- Stalwart makes the DKIM keys, and accounts can hold addresses in the domain.
- Mail from our users to the domain goes to its MX, so to Proton.
- Port 25 answers `550 5.7.1 Relay not allowed`, for good: the sender's server
  gives up and does not try again.
- Nobody can log in with an address in the domain. Mail sent from one has no
  DKIM signature.

Prepare, days ahead:

1. Deploy with `false`. Print the records with the command under
   [Public side](#public-side), `--where name=<domain>`.
2. Copy the two `_domainkey` records into `mail_giga_dkim` in
   `dns/mail_giga.tf`, a long value as one string. Then:

   ```sh
   tofu plan -target=cloudflare_dns_record.mail_giga_dkim
   tofu apply -target=cloudflare_dns_record.mail_giga_dkim
   dig +short TXT <selector>._domainkey.<domain> @1.1.1.1
   ```

3. In `/admin`, give the accounts every address the domain has at Proton,
   `postmaster@` and `abuse@`. A catch-all goes on the domain; a deploy does not
   remove it. Add the addresses as aliases, with the account itself still named
   in `headscale.no`: after a way back, an account named in the domain cannot
   log in to its mail.

Move, in this order. Never the MX first: every sender would get the `550`.

1. Apply `mail_giga_discovery` and `mail_giga_srv`: the certificate needs the
   names.
2. Look for mail of our users that still waits for the domain's old server:

   ```sh
   stalwart-cli query QueuedMessage --fields recipients --json
   ```

   With the `STALWART_` variables from [Public side](#public-side). After the
   switch it is delivered here, but mail to a list or a catch-all address goes
   back to its sender: wait until it has left.

3. Set the domain to `true` and deploy. Mail between our own users now stays
   here. Stalwart does not restart for it. Check from outside that port 25 takes
   an address, and refuses one that does not exist, unless a catch-all is set:

   ```sh
   nix run nixpkgs#swaks -- --server mail.kradalby.no --quit-after RCPT \
     --from probe@example.org --to <address>
   ```

4. Apply the MX (`dalby_mx`, `kradalby_mx`, `fap_mx`) and DMARC records. Old
   answers live five minutes in caches, some longer: Proton gets mail for a
   while, so copy its mailbox once more a day later.

Back, in the reverse order:

1. Put the Proton MX records back and apply.
2. Wait until `journalctl -u stalwart` shows no more outside mail for the
   domain, an hour at least.
3. Set the domain to `false` and deploy. Mail that came here stays here only.

When Proton is gone, drop its SPF `include`, DKIM CNAMEs and verification
records.

## Relay for the big providers

Not in use. Switch it on when Gmail, Apple or Microsoft still junk normal mail
from a real domain, sent to people who never wrote with it. Mail from our users
to the domains in `relay.nix` then goes over the tailnet to
[`gw.giga`](../gw.giga/mail.nix), and from there through Gigahost's mail filter,
the way of all fleet mail. Other mail stays direct: also mail that a filter rule
or a list forwards for a stranger, and mail over 10 MB, the filter's limit.

The price:

- The filter is a Proxmox Mail Gateway, and Gigahost can read that mail there.
  It scans after it has said yes, so what it holds back is lost without a bounce.
- It can break our DKIM signature on some mail, such as HTML with an attachment
  ([bug 4675](https://bugzilla.proxmox.com/show_bug.cgi?id=4675)). DMARC then
  passes by SPF alone, so the SPF records must name the filter.
- Other Gigahost customers send from the same address. It takes any sender
  without a login, so with those SPF records they can send as our domains and pass.
- A taken-over mail VM can send as anyone through `gw.giga`, and spoil the way
  that alert mail takes.
- `gw.giga` encrypts to the filter when it can. The filter's certificate is
  self-signed, so nobody checks it. MTA-STS and DANE of the provider do not
  apply on this way.

On:

1. In the infrastructure repo, grant `tag:mail` port 25 on `tag:smtp`.
2. There, add `ip4:185.125.171.5` before the `all` of the SPF record of every
   domain our users send from: `dns/`, and `gigahost/dns.tf` for `headscale.no`.
   Wait out the TTL.
3. Test the way before it gets real mail, from this host:

   ```sh
   curl -sv smtp://100.88.67.70 --mail-from postmaster@headscale.no \
     --mail-rcpt <outside mailbox> -T message.eml
   ```

   In the outside mailbox, open Show original. SPF and DMARC pass for
   `headscale.no`, from `185.125.171.5`. The message has no DKIM signature.

4. Set `mail.gigahostRelay = true` in `default.nix`, merge and deploy.
5. Send two normal mails to a Gmail mailbox, one of them HTML with an attachment.
   SPF and DMARC pass for both, from `185.125.171.5`. A mail to another provider
   still comes from `185.243.216.96`.

If `gw.giga` is down or refuses, mail waits in the queue and is tried again. It
never goes direct instead.

Off: set `mail.gigahostRelay = false` and deploy. Mail that is still in the queue
goes direct at its next try. Only after that deploy may the line go: Stalwart
keeps the settings it has, so without `false` first the relay stays on. Then
take back the grant and the SPF change.

## Webmail

`https://mail.kradalby.no/webmail/` is [Bulwark](https://bulwarkmail.org) Lite:
static files that Stalwart serves from the store, no extra service. It has
mail, calendars, contacts, files and filter rules.

- After a deploy that adds or bumps a web app, `systemctl restart stalwart`:
  Stalwart unpacks bundles on start.
- Password, 2FA, app passwords and API keys are on `/account`; the webmail's
  token does not reach them.
- No update notice: watch the Bulwark releases for security fixes and bump
  `bulwark-webmail` in the `mail` tack group.
- Moving, archiving or deleting a message takes it out of every other mailbox,
  the `Labels/` ones too. To keep them, use Copy to, then Remove from this
  folder.
- It shows only keywords that start with `$label:` as tags.

## Round-trip probe

`mail-roundtrip` on core.oracldn sends a mail to a probe account here every half
hour, reads it back over IMAP and deletes it. `MailRoundTripStale` pages when a
leg has had no success for 90 minutes.

- `mx`: from another provider to port 25 on the public name, without a login. It
  proves the listener, the certificate, that the probe address is accepted, and
  delivery. It connects to the name directly, so it does not read the MX record,
  and says nothing about the other domains.
- `out` and `in`: to and from a mailbox at an outside provider. They prove that
  mail leaves, that the provider takes it, and that it finds us through DNS. They
  run only when that mailbox is in the secret.

Junk counts as arrived: a leg is about transport, not about the spam score.

Setup:

1. In `/admin`, create a normal user for the probe only, in `headscale.no`, with
   a long random password. No 2FA, no `allowedIps`, no other address.
2. Uncomment `mail-roundtrip.age` in `secrets/secrets.nix`, then
   `ragenix --rules secrets/secrets.nix -e secrets/mail-roundtrip.age`:

   ```sh
   PROBE_ADDRESS=<address>
   PROBE_PASSWORD=<password>
   ```

3. Commit both files and deploy core.oracldn. Until then the alert fires.

For `out` and `in`, add a mailbox used for nothing else to the same secret. The
provider must take a plain password, SMTP on 465 and IMAP on 993:

```sh
EXTERNAL_ADDRESS=<address>
EXTERNAL_PASSWORD=<password>
EXTERNAL_SMTP=<server name>
EXTERNAL_IMAP=<server name>
```

To drop a leg, also delete its `mail-roundtrip-<leg>.prom` on core.oracldn.

## AI spam filter

Mail the other checks cannot decide goes to Anthropic: addresses, subject,
links, attachment names and the start of the body, in `Shadow` mode too. The
verdict is in the `X-Spam-AI` header and the journal; `Shadow` never changes
the score. To enforce, set `SpamAi.mode` to `Automatic` in `stalwart.nix`.

```sh
journalctl -u stalwart -g '^AI ' -o json-pretty \
  --output-fields=MESSAGE,CATEGORY,PROBABILITY,DETAILS,REASON
```

## Metrics

core.oracldn reads the queue and the bounces from `/metrics/prometheus`, over the
tailnet. It is off until `secrets/stalwart-metrics.age` exists:

1. Apply the grant from `tag:monitoring` to port 443 of `tag:mail`
   (infrastructure, `tailscale/policy.hujson`).
2. Uncomment `stalwart-metrics.age` in `secrets/secrets.nix`, then put one line of
   random text in it (`openssl rand -hex 32`):
   `ragenix --rules secrets/secrets.nix -e secrets/stalwart-metrics.age`.
3. Deploy mail.giga, which restarts Stalwart, then core.oracldn.

`StalwartMetricsMissing` means the scrape works but the queue is not in it: only a
valid Enterprise licence exports it.

## Storage

`/var/lib/stalwart` is the `rpool/data/stalwart` mount; Stalwart does not
start without it.

The dataset is encrypted. Its key is only in setec; `zfs-key-rpool-data-stalwart`
fetches it on every boot. This is an off switch for a copy of the disk, and
nothing more: the running VM, its host and any copy of the node's tailnet
identity can read the mail. The rest of the root disk is plain.

- Never boot a generation from before commit `19f754f9`: it waits for the key on
  the console, forever. One from there, but before `da2a1479`, has no key unit. It
  reaches SSH with mail down: load the key by hand, then
  `systemctl start stalwart stalwart-provision`.
- Undo: sanoid keeps 48 hourly snapshots of the dataset.
- Backup: restic copies the newest snapshot at ten past every hour to tjoda,
  ldn and jotta. Kept: hourly for 2 days, daily for 30, weekly for 90. The
  prune is weekly, so the oldest goes up to a week later.

A new repository needs `restic-<site> init` once. Before the ldn one,
storage.ldn must run a config that excludes it from its own Jotta backup.

## Store is locked

Without the key, Stalwart and the backups wait. They do not fail, and they
start by themselves when the key arrives; the key unit tries every 15 seconds.
SSH works. The boot does not finish, and a deploy activates but reports the key
unit as failed, or waits; Ctrl-C is safe. Deploy again after the unlock: a deploy
that did not succeed is not in the boot menu, and the next reboot takes the old
generation. Two alerts report it: `SystemdUnitActivatingTooLong`, and
`ServiceRestartLoop`, which calls it crash-looping.

```sh
journalctl -u zfs-key-rpool-data-stalwart -n 20
```

`ServiceFailed` for `zfs-key-check-rpool-data-stalwart` comes earlier: mail still
runs, but the daily check could not open the store with the key in setec. Do not
reboot. Its journal shows one of the causes below. After the fix, start it again.

- `no such host`: this node cannot see setec. The grant for `tag:mail` in the
  infrastructure repo is gone, or the node is off the tailnet
  (`tailscale status`).
- `access denied`: the grant is there, but not for this secret.
- `i/o timeout`: setec is down, on ts1p.ldn.
- `Incorrect key`: another version of the secret is active. `setec info` lists
  them; `setec activate stalwart/giga/zfs-key <version>`. Set `SETEC_SERVER` as
  under [Move the store](#move-the-store-to-a-new-dataset).
- `no key of its own`: the dataset is plain. Someone replaced it.

By hand, from a machine that may read the secret. When setec is down, `secret`
reads it from 1Password: use a machine where `op` is signed in. The waiting unit
then sees the key and goes on:

```sh
secret stalwart/giga/zfs-key |
  ssh root@mail-giga zfs load-key -L prompt rpool/data/stalwart
```

## Disk, server or snapshot in wrong hands

SSH and deploys go over the tailnet, so step 1 ends both. The way in is then
Incus:

```sh
incus exec core-giga:mail --env PATH=/run/current-system/sw/bin -- bash
```

1. Remove the node `mail-giga` from the tailnet, at once. That cuts the key and
   the backup servers. Removing only the grant leaves the backups reachable.
2. Was the key fetched since the copy was made? On ts1p.ldn and ts1p.giga:
   `grep stalwart/giga/zfs-key /var/lib/ts1p/audit.log`. Our own boots are in
   there too.
   If a ts1p host or its 1Password token may be taken too, or you cannot get into
   the tailnet admin, revoke setec's access to 1Password, for both hosts:
   [ts1p.ldn](../ts1p.ldn/README.md). That cuts off every host, not only this
   one, and only once ts1p is stopped on both: it goes on from memory.
3. Replace what the root disk holds in plain. First the VM's SSH host key, also
   in `secrets/secrets.nix`, and `ragenix --rules secrets/secrets.nix -r`: this
   repo is public, and the old key decrypts every new secret made for it. Then
   the recovery admin password, which also works from the internet, the restic
   password, the Anthropic key, the licence, and the TLS key in
   `/var/lib/stalwart-tls`. The keys of the public certificate and DKIM are in
   the store. Replace them if the key was fetched, or if the lost copy has the
   store in plain: `rpool/data/stalwart-old` from before the encryption, or an
   Incus snapshot that holds it. Then the mail is out too, whatever the audit
   log says.
4. If the VM is still ours, join it again with a new single-use key
   (infrastructure `tailscale/authkey_mail.tf`), through Incus as in step 2 of
   [dev.giga](../dev.giga/README.md#rebuild). Then deploy, for the new secrets.
5. If the key was fetched, or you cannot tell: move the store to a new dataset
   with a new key, below. `zfs change-key` is not enough, because the data key
   inside stays the same.

## Move the store to a new dataset

For a new key. It needs free space for three times the store. Not in the first
quarter of an hour, when the snapshot and the backups run.

First look for leftovers of an earlier move, `zfs list -r rpool/data`. `copy`
refuses while `stalwart-old` or `stalwart-new` exists: finish the cleanup of that
move, step 6. Never destroy a `stalwart-old` without kradalby's word.

`move-store.sh` stops at the first error and destroys nothing. In bash, from
dev.ldn:

```sh
export SETEC_SERVER=https://setec.dalby.ts.net
move() { ssh root@mail-giga bash -s -- "$@" <machines/mail.giga/move-store.sh; }
```

1. Make the key. Do not activate it yet: a reboot needs the old one until the
   new store is in place. `put` prints the version, `<n>` below.

   ```sh
   head -c 32 /dev/urandom | basenc --base16 -w0 |
     setec put stalwart/giga/zfs-key
   ```

2. `move copy <n>`. Mail stays up. After a reboot, destroy
   `rpool/data/stalwart-new` and copy again.
3. `move swap <n>`. Mail goes down for seconds, and comes back from the new
   store. Only the host itself reaches it and no mail goes out; other servers
   retry.
4. Check the mail through a tunnel, `ssh -L 8443:localhost:443 root@mail-giga`.
   Bad: `move undo`, back on the old store and the old key. What you did in the
   check is lost, nothing else.
5. Good: note the active version, `setec info stalwart/giga/zfs-key`. Then
   `setec activate stalwart/giga/zfs-key <n>` and `move open`, which refuses when
   the active key is not the store's. From here there is no undo: new mail is
   only in the new store. If `open` fails, run it again.
6. Later, in this order: `zfs destroy -r rpool/data/stalwart-old`; every `@move-`
   snapshot, also from attempts that failed, since sanoid never prunes them; and
   the old key version with `setec delete-version`, since `tag:mail` can read
   every version. dev.ldn may not delete: do that from your own machine. Incus
   snapshots on core-giga hold the old store longer.

   ```sh
   zfs list -Ho name -t snapshot rpool/data/stalwart | grep @move-
   ```

After a reboot, or a lost connection once
`flock -n /run/move-store.lock true` works on the VM, `zfs list` says how to go on:

- `stalwart` and `stalwart-old`: swapped, unless `stalwart-old` is from an earlier
  move. Check that `<n>` opens the store:

  ```sh
  setec get --version <n> stalwart/giga/zfs-key |
    ssh root@mail-giga zfs load-key -n -L prompt rpool/data/stalwart
  ```

  An error: do not activate `<n>`, or the next boot stays locked. Verified:
  activate `<n>`, then `move open`. After a reboot `undo` refuses, because mail
  may have come in. Without setec the store stays locked until setec is back, as
  on every boot.

- One of the two is missing: `move undo`. If you had activated `<n>`, activate
  the old version again first.

## Restore

Any site works; the path names the site. In bash, from dev.ldn. Pick the newest
snapshot from before the damage; `latest` may already hold it:

```sh
ssh root@mail-giga restic-tjoda snapshots
```

This stops at the first error, and starts mail only after a good restore:

```sh
ssh root@mail-giga bash -s -- <id> <<'EOF'
set -euo pipefail
# Staying in the directory keeps it mounted.
cd /var/lib/stalwart
if [ "$(findmnt -no SOURCE /var/lib/stalwart)" != rpool/data/stalwart ]; then
  echo "STOP: the store is not mounted. Nothing was changed"
  exit 1
fi
if zfs list -Ho name -t snapshot rpool/data/stalwart | grep -e '-restore$'; then
  echo "STOP: left from an earlier restore. Nothing was changed"
  exit 1
fi
# No snapshot or backup of a half-restored store.
systemctl stop sanoid.timer restic-backups-{tjoda,ldn,jotta}.timer
systemctl stop sanoid restic-backups-{tjoda,ldn,jotta} stalwart stalwart-provision
zfs snapshot rpool/data/stalwart@before-restore
restic-tjoda restore "$1:/run/backup/tjoda/stalwart" --target /var/lib/stalwart --delete
systemctl start stalwart stalwart-provision
echo "restored"
EOF
```

After a lost connection, wait until `pgrep restic` on the VM finds nothing. No
`restored`, or the mail is wrong: go back to the store from before. Mail that
came in since the restore is lost. Not after a `STOP`. If there is no
`@before-restore` yet, nothing was changed: only start what was stopped.

```sh
ssh root@mail-giga bash -s <<'EOF'
set -euo pipefail
systemctl stop stalwart stalwart-provision
zfs rollback rpool/data/stalwart@before-restore
systemctl start stalwart stalwart-provision
EOF
```

Check the mail. Then start the backups, in both cases. They take the newest
snapshot, so make a good one first:

```sh
ssh root@mail-giga bash -s <<'EOF'
set -euo pipefail
zfs snapshot rpool/data/stalwart@after-restore
systemctl start sanoid.timer restic-backups-{tjoda,ldn,jotta}.timer
zfs destroy rpool/data/stalwart@before-restore
EOF
```

A day later, `zfs destroy rpool/data/stalwart@after-restore`: sanoid never prunes
it.

Prove a restore from each site before any real domain moves.

### Restore test

`stalwart-restore-test-<site>` restores the newest backup of a site beside the
store, into an encrypted dataset whose key is thrown away, and compares every
file with the ZFS snapshot the backup was made from. tjoda runs on Saturday, ldn
on Sunday, jotta on the 15th. The copy is destroyed in every case.

It proves the bytes, not that Stalwart opens them; the `mail-giga` check does
that with a store of its own.

A run may start only between :15 and :29, not at 03 UTC, and not beside a restic
job; else it is skipped, and the journal says why. It has 30 minutes. A store too
big for that fails the test: then it needs another window. After the first deploy
run all three by hand, or `StalwartRestoreTestMissing` fires a day later:

```sh
ssh root@mail-giga systemctl start stalwart-restore-test-{tjoda,ldn,jotta}
```

## Lost VM or lost key

An empty store has no accounts. Port 25 then answers every sender with a
permanent `550`, and that mail is lost. While the port is closed, other servers
retry for days. So mail stays closed until the restore is checked.

If the key is gone but the store is still mounted, do not reboot:
[move the store](#move-the-store-to-a-new-dataset) to a new key. That does not
need the old one. Else:

1. Set `mail.publicListeners` and `mail.inboundSmtp` to `false` in `default.nix`,
   and merge.
2. Lost VM: make a new one, see
   [core.giga](../core.giga/README.md#bringing-up-a-guest), then
   [First deploy](#first-deploy).

   Lost key: deploy first, so that the ports are closed. Then
   `zfs rename -u rpool/data/stalwart rpool/data/stalwart-locked`, put a new key in
   setec and activate it, and create the dataset (command in
   [`zfs-setec.nix`](../../modules/zfs-setec.nix)). Stalwart starts on it by
   itself. Deploy again, for the next boot.

3. [Restore](#restore). The newest backups may be of the empty store.
4. Check the mail through a tunnel, `ssh -L 8443:localhost:443 root@mail-giga`.
5. Set both switches back to `true`, merge and deploy.

## Test

`nix build .#checks.x86_64-linux.mail-giga` boots this host's network,
storage and Stalwart modules: the store needs the dataset and its key, the public ports
follow the switches, TCP 25 never leaves through `dmz`, a tailnet-only admin
cannot log in from `wan`, a test CA issues the public certificate, Exchange
clients find the server and log in, the webmail loads and a user logs in to
it, port 25 relays nothing, outbound mail is DKIM-signed, the AI spam filter is
in shadow mode (without a licence it calls no model), a domain moves here from
its old provider and back, the relay gets mail for Gmail only while it is on, and a
deleted store comes back from restic with its mail.

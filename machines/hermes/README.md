# hermes

Untrusted [Hermes Agent](https://github.com/NousResearch/hermes-agent) VM on
`core-giga` (incus `giga_guests.tf`). User `hermes`: no sudo, no SSH keys, no
infra credentials.

## What runs

| unit (user)                       | what                                                                                                                     |
| --------------------------------- | ------------------------------------------------------------------------------------------------------------------------ |
| `hermes-agent`                    | gateway, cron, Telegram, Discord, Webapp `127.0.0.1:9120`. Codex `gpt-6.3-astra`, fallback Claude `sonnet` (setec token) |
| `sway`                            | headless desktop, 1680x1050, software rendering; raises `graphical-session.target` for the units below                   |
| `hermes-browser`                  | headed Chromium, CDP `127.0.0.1:9222`; take over remotely for logins/CAPTCHAs                                            |
| `wayvnc`                          | VNC on `tailscale0:5900`, password `hermes-vnc.age`                                                                      |
| `tailremote`                      | H.264 desktop in a browser, `127.0.0.1:7442`; video over UDP                                                             |
| `hermes-tailscale-serve` (system) | `https://hermes.dalby.ts.net` → Webapp (tsidp SSO), `:7443` → TailRemote, `:8642/v1` → API (key in `hermes-api.age`)     |
| `tsfidod` (system, socket)        | virtual FIDO2 key for the browser, backed by a key in the owner's Mac; `tailscale0:7717`, needs `kradalby.no/cap/tsfido` |

## Desktop

- TailRemote: `https://hermes.dalby.ts.net:7443`, any browser. Best on a slow
  link. It has no login: the tailnet policy is the only gate.
- VNC: `vnc://hermes.dalby.ts.net`, macOS Screen Sharing or RDM, password only.
  Screen Sharing gets lossless frames, so video is choppy on a slow link.
- VNC does not go through Serve: the proxy's buffers fill with stale frames.

Tailnet: you → 22/443/5900/7443/7717/8642 and UDP 32768-60999 (TailRemote video),
monitoring → 9100/9558. Hermes → setec (`claude/kradalby/oauth-token` only),
`tag:idp`, `tag:tsjit`, `tag:mcp-gate`, plus `tag:cache` from a broad grant. All
hub groups and `tsjit` are `trust: full`: tsjit limits access,
not a prompt per call.

Hermes reads all of your mail. Changing and sending needs `mail-send`: [mail-mcp.md](../mcp.giga/mail-mcp.md).

## Skills

Every skill in `rc/claude/commands` and `rc/skills` is in the prompt of each new
session, read-only. Hermes writes its own skills to `~/.hermes/skills`. Some
need tools that this host does not have, such as Mail.app or `rex`.

## Temporary access

Hub groups `dev`, `research`, `personal` and `mail` are always open. The agent asks
[tsjit](https://github.com/kradalby/tsjit) for the rest, and kradalby answers on a
phone. No level gives it root SSH.

| Level          | Longest | Opens                                 |
| -------------- | ------- | ------------------------------------- |
| `elevated`     | 2 h     | `picnic-write`, `cook-write`, `infra` |
| `github-write` | 2 h     | `github-write`                        |
| `mail-send`    | 30 min  | `mail-write`                          |
| `kvm`          | 2 h     | the four `kvm-*` groups               |

## Bootstrap

Inbound is closed and the stock image lacks tailscaled, so the first closure
goes through the Incus agent:

```sh
in='incus exec core-giga:hermes --env PATH=/run/current-system/sw/bin --'
```

1. Infrastructure: apply `tailscale/` (tag, grants, `hermes_authkey`).
2. `$in cat /etc/ssh/ssh_host_ed25519_key.pub` → `hermes = [ … ]` in
   `secrets/secrets.nix` (never `hosts`: that joins `global`). Join key →
   `hermes-tskey.age`.
3. Secrets: `hermes-env.age` (`TELEGRAM_BOT_TOKEN`, `TELEGRAM_ALLOWED_USERS`,
   `DISCORD_BOT_TOKEN`, `DISCORD_ALLOWED_USERS`); `hermes-oidc.age`
   (`HERMES_DASHBOARD_OIDC_{ISSUER,CLIENT_ID,CLIENT_SECRET}`, client in
   https://idp.dalby.ts.net with redirect `https://hermes.dalby.ts.net/auth/callback`).
4. First deploy:

   ```sh
   sys=$(nix build --no-link --print-out-paths .#nixosConfigurations.hermes.config.system.build.toplevel)
   nix-store --export $(nix-store -qR "$sys") | $in nix-store --import
   $in nix-env -p /nix/var/nix/profiles/system --set "$sys"
   $in "$sys/bin/switch-to-configuration" boot
   incus restart core-giga:hermes
   ```

5. Codex: `sudo -iu hermes hermes auth add openai-codex`.

## Ops

- Deploy: `nh os switch . -H hermes --target-host root@hermes` (from a
  `group:kradalby` device), else step 4 with `switch`.
- Logs: `sudo -iu hermes journalctl --user -u hermes-agent -f`.
- Update: `tack update hermes-agent hermes-official-plugins`; keep
  `_config_version` in `machines/kradalby-llm` in step.
- Claude token: rotate `claude/kradalby/oauth-token` in setec; fetched hourly.
- idp down: `plugins.disabled = [ "basic" ]` hides the password login still in
  `hermes-env.age`; drop it and deploy.
- Backups: restic (`restic.nix`) hourly to tjoda/ldn/jotta: sqlite dumps of
  `state`/`kanban`/`projects` plus `memories/ skills/ cron/ sessions/`; no
  credentials. Restore: `restic-tjoda restore latest --target /`, then
  `xz -dc` the dump into `~/.hermes/<db>.db` with `hermes-agent` stopped.
- Undo: `incus snapshot restore --diskonly core-giga:hermes <snap>` (daily,
  14 days; same disks, brings back credentials). Never without
  `--diskonly`: a full restore also writes back the snapshot's config and
  devices, which can drop delete protection and drifts from Terraform. On
  ZFS this reaches only the newest snapshot; for an older one see the
  Storage section of infrastructure `incus/giga.md`.

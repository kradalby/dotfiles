# hermes

Untrusted [Hermes Agent](https://github.com/NousResearch/hermes-agent) VM on
`core-giga` (incus `giga_guests.tf`). User `hermes`: no sudo, no SSH keys, no
infra credentials.

## What runs

| unit (user)                       | what                                                                                                                              |
| --------------------------------- | --------------------------------------------------------------------------------------------------------------------------------- |
| `hermes-agent`                    | gateway, cron, Telegram, Discord, Webapp `127.0.0.1:9120`. Claude `sonnet` (setec token), fallback Codex `gpt-6.2-sol`            |
| `hermes-browser`                  | headed Chromium, CDP `127.0.0.1:9222`; take over in VNC for logins/CAPTCHAs                                                       |
| `x11vnc`                          | XFCE `:0` on `127.0.0.1:5900`, password `hermes-vnc.age`                                                                          |
| `hermes-tailscale-serve` (system) | `https://hermes.dalby.ts.net` → Webapp (tsidp SSO), `:8642/v1` → API (key in `hermes-api.age`), `vnc://hermes.dalby.ts.net` → VNC |

Tailnet: you → 22/443/5900/8642, monitoring → 9100/9558. Hermes → setec
(`claude/kradalby/oauth-token` only), `tag:idp`, `svc:mcp` (every hub server:
v1 tradeoff), plus `tag:cache` and `svc:grafana-mcp` from broad grants. Only
`hub-research` is `trust: full`.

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
- Undo: `incus snapshot restore core-giga:hermes <snap>` (daily, 14 days;
  same disks, brings back credentials).

## Risk

- The agent reads every credential it uses: `.hermes/{auth.json,.env}`, the
  Chromium profile, `/var/lib/setec-secrets/claude-hermes`. Snapshots hold
  them too. On suspicion revoke at the issuer (Claude, ChatGPT, BotFather,
  Discord, tsidp client, Tailscale node), then rebuild the VM.
- Approvals stop only dangerous shell patterns and untrusted MCP calls; cron
  refuses anything that would prompt. `/etc/hermes/config.yaml` pins
  `hermes.nix` over the agent's own config, but keys it does not set persist.
- Boundaries are the VM, the Incus ACL, the gateway and the tailnet policy.
  `tag:backup-client` reaches the `--no-auth` restic servers, so a hijacked
  Hermes can touch other hosts' repos (accepted).
- Spend: Hermes only warns on Claude extra usage (a setup-token reports no
  plan usage). Keep extra usage off on Claude and credits off on ChatGPT; keep
  no payment details in the browser.

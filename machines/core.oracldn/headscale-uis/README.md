# Headscale test consoles

Ten web UIs for the Headscale server on `core.oracldn`. Owner-only Tailscale services: `https://<name>.dalby.ts.net`, names in [`consoles.nix`](consoles.nix). The tailnet grant is the only access control for Panescale and Headplane.

## Sign in

- **Headplane, Panescale**: nothing to do.
- **Headscale Panel, Yoofi**: user `admin`, password in `/var/lib/headscale-ui-credentials/<name>-password` on the host.
- **Static consoles** (the rest): enter the site origin as server URL and a key from `sudo headscale api keys create`. WebUI also wants base domain `fap`.

The server-side consoles share one generated API key. It renews itself. All console state is disposable: delete `/var/lib/<name>` and restart the unit.

## Known limits

- **Headscale-UI**: user create returns HTTP 415.
- **Headscale Web**: stops at its Headscale 0.29.x version check.
- **Headscale WebUI**: reload once after sign-in.
- **Headscale Panel**: no running-config view; Headscale has no `GET /api/v1/config`.
- **Panescale**: "Move machine" returns HTTP 404; Headscale has no such route.

## Update

Pins are frozen. Name them to move them:

```sh
tack update headscale-uis
nix build .#checks.x86_64-linux.headscale-uis
```

On a dependency hash mismatch, copy the `got:` hash into [`hashes.json`](hashes.json).

The services and their access policy live in `kradalby/infrastructure` (`tailscale/services.tf`, `tailscale/policy.hujson`). Apply those before the host deploy.

# Headscale test consoles

`core.oracldn` serves these consoles through owner-only Tailscale Services. Open the links from a device signed in to `group:kradalby` on the `dalby.ts.net` tailnet. Each UI manages the same Headscale server. User, node, key and route changes take effect on that server. Its Nix-managed ACL supports reading and validation. Edit [`../headscale.nix`](../headscale.nix) to persist a policy change.

## First login

On `core.oracldn`, create a Headscale **API key**. The command displays the key once. You can paste the same key into multiple consoles. Create a fresh one and repeat setup when it expires.

```sh
sudo headscale api keys create --expiry 90d
```

In the table, **site origin** means `https://` plus the hostname of the UI you opened, with no path. Its reverse proxy forwards `/api/v1` to local Headscale. **Loopback** means `http://127.0.0.1:8080`, for forms where the app's backend makes the request.

| Open after deployment                                                             | First-run setup                                                                                                                                                                            |
| --------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| [Headplane](https://headplane.dalby.ts.net/admin/login)                           | Sign in with the API key. The server URL is already configured.                                                                                                                            |
| [gurucomputing Headscale-UI](https://headscale-ui.dalby.ts.net/web/settings.html) | Enter the site origin and key in Settings. Select **Save API Key**.                                                                                                                        |
| [GoodiesHQ Headscale-Admin](https://headscale-admin.dalby.ts.net/admin/settings)  | Set **API URL** to the site origin, paste the key and select **Save Settings**.                                                                                                            |
| [Headscale Piying](https://headscale-piying.dalby.ts.net/dashboard/login)         | Keep the default API prefix and sign in with the key.                                                                                                                                      |
| [MunMunMiao Headscale UI](https://headscale-munmun.dalby.ts.net/)                 | Choose a new profile, enter the site origin and key, and choose a profile password to save it in this browser. The one-time connection also accepts the key.                               |
| [HeadControl](https://headcontrol.dalby.ts.net/setup)                             | Set **Headscale Base URL** to loopback, paste the key, test the connection and save.                                                                                                       |
| [Headscale Panel](https://headscale-panel.dalby.ts.net/panel/)                    | Keep the loopback address and **Enable TLS** off. Paste the key and select **Check Connectivity**. Set the Panel admin username, email and password within the 30-minute first-run window. |
| [Mystery00 Headscale Web](https://headscale-web.dalby.ts.net/)                    | Enter the site origin and key, then select **Connect**. The upstream release targets Headscale 0.29.x and enforces a version check.                                                        |
| [jamebal Headscale WebUI](https://headscale-webui.dalby.ts.net/)                  | Enter the site origin, `fap` as **Base Domain**, and the key.                                                                                                                              |
| [Yoofi Headscale UI](https://headscale-yoofi.dalby.ts.net/)                       | Create an admin account, then select **Add API Key**. The server URL is preset. Passwords accept letters, digits and `._#@`.                                                               |
| [Panescale](https://panescale.dalby.ts.net/)                                      | This server-side app reads `HEADSCALE_API_KEY` from its environment. Set it on the host as described below, then open the UI.                                                              |

For Panescale, run these commands on `core.oracldn` after deployment. They issue a dedicated key directly into the service's environment file. Repeat to replace an expired key. Other consoles can keep their existing keys.

```sh
sudo sh -eu -c '
  umask 077
  key=$(headscale api keys create --expiry 90d)
  file=/var/lib/headscale-ui-credentials/panescale.env
  printf "HEADSCALE_API_KEY=%s\n" "$key" > "$file.new"
  mv "$file.new" "$file"
  systemctl restart panescale
'
```

## Updates and local checks

```sh
tack look headscale-uis headscale
tack update headscale-uis headscale
nix build --max-jobs 1 --cores 2 .#checks.x86_64-linux.headscale-uis
nix eval --raw .#nixosConfigurations.core-oracldn.config.system.build.toplevel.drvPath
```

Tack tracks the published static archives for gurucomputing, GoodiesHQ and Mystery00. Other consoles build from their pinned upstream sources. Panel tracks `feat-0.30` for its HTTP client. Dependency hashes live in `hashes.json`. Piying disables remote font inlining for the offline Angular build. The Bun builds fix Vite's launcher shebang for the Nix sandbox. Headplane builds its upstream SSH WASM artifact.

The VM exercises first-run flows against disposable Headscale state and checks raw listener isolation from a second guest. It serves the original pinned HTMX script to HeadControl's browser test because the build VM has no CDN access. The deployed page retains its upstream CDN URL. Register the [companion Tailscale services and access policy](https://github.com/kradalby/infrastructure/pull/22) before deploying the host.

## Compatibility with the pinned Headscale main

- **Headscale-UI** loads users. Its native user-create form sends JSON as plain text, so Headscale responds with HTTP 415.
- **Headscale Web** stops at its Headscale 0.29.x version check.
- **Headscale WebUI** can show an empty Users table immediately after sign-in. Reload to apply the newly saved API URL to its existing client instances.
- **Headscale Panel** can manage users, but the live running-config view requires `GET /api/v1/config`, which this Headscale build lacks.
- **Panescale** carries a small node-mapper patch for current `/api/v1/node` responses. It reads `tags`, accepts tag-owned nodes with no user, and keeps support for older tag fields. Remove the patch once the pinned upstream supports these fields.

## Exclusions

Activity is based on branch commit history over the year ending 2026-12-04. The [stable UI list](https://headscale.net/stable/ref/integration/web-ui/) and [development UI list](https://headscale.net/development/ref/integration/web-ui/) supplied the initial candidates. The suite also includes active HTTP clients found outside those lists.

- HeadscaleUi, Ouroboros and Unraid Headscale Admin each have a single branch with no commits in the activity window. Ouroboros also targets self-service. [HeadscaleUi](https://github.com/simcu/headscale-ui/branches) · [Ouroboros](https://github.com/yellowsink/ouroboros/branches) · [Unraid Headscale Admin](https://github.com/ich777/unraid-headscale-admin/branches)
- Headscale Console runs a WASM Tailscale client for browser SSH, VNC and RDP. Its listed repository has no `/api/v1` admin client. [Headscale Console](https://github.com/rickli-cloud/headscale-console/blob/main/docs/architecture.md)
- Headscale Manager is active and calls `/api/v1`. Its Android-first startup invokes native notifications and pins Workmanager 0.9.0+3. ACL tools call native `dart:io` APIs. Its README lists Web as a Flutter target. A usable browser build of these paths was not established. [Headscale Manager](https://github.com/hkdone/headscalemanager/tree/21d65b1ef19c4b37b4a9c7ee76e5183dca50453f) · [Workmanager 0.9.0+3](https://pub.dev/packages/workmanager/versions/0.9.0+3)

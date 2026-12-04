# Headscale test consoles

`core.oracldn` runs these consoles against the same Headscale database. The login boundary is the owner-only Tailscale service grant in the companion infrastructure repo. The VIPs terminate HTTPS and forward to separate private Unix sockets. The consoles use the fixed Headscale HTTP listener on `127.0.0.1:8080`.

| Console                 | HTTPS entry point                                                                            | Upstream                                                                               |
| ----------------------- | -------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------- |
| Headscale-UI            | [headscale-ui.dalby.ts.net/web/](https://headscale-ui.dalby.ts.net/web/)                     | [gurucomputing `master`](https://github.com/gurucomputing/headscale-ui/tree/master)    |
| Headplane               | [headplane.dalby.ts.net/admin/](https://headplane.dalby.ts.net/admin/)                       | [tale `main`](https://github.com/tale/headplane/tree/main)                             |
| Headscale-Admin         | [headscale-admin.dalby.ts.net/admin/](https://headscale-admin.dalby.ts.net/admin/)           | [GoodiesHQ `dev`](https://github.com/GoodiesHQ/headscale-admin/tree/dev)               |
| Headscale Piying        | [headscale-piying.dalby.ts.net/dashboard/](https://headscale-piying.dalby.ts.net/dashboard/) | [wszgrcy `master`](https://github.com/wszgrcy/headscale-piying/tree/master)            |
| HeadControl             | [headcontrol.dalby.ts.net](https://headcontrol.dalby.ts.net/)                                | [ahmadzip `main`](https://github.com/ahmadzip/HeadControl/tree/main)                   |
| Headscale Panel         | [headscale-panel.dalby.ts.net/panel/](https://headscale-panel.dalby.ts.net/panel/)           | [headscale-panel `feat-0.30`](https://github.com/headscale-panel/panel/tree/feat-0.30) |
| MunMunMiao Headscale UI | [headscale-munmun.dalby.ts.net](https://headscale-munmun.dalby.ts.net/)                      | [MunMunMiao `main`](https://github.com/MunMunMiao/headscale-ui/tree/main)              |
| Headscale Web           | [headscale-web.dalby.ts.net](https://headscale-web.dalby.ts.net/)                            | [Mystery00 releases](https://github.com/Mystery00/headscale-web/releases)              |
| Headscale WebUI         | [headscale-webui.dalby.ts.net](https://headscale-webui.dalby.ts.net/)                        | [jamebal `main`](https://github.com/jamebal/headscale-webui/tree/main)                 |
| Headscale UI (Yoofi)    | [headscale-yoofi.dalby.ts.net](https://headscale-yoofi.dalby.ts.net/)                        | [ernestoyoofi `main`](https://github.com/ernestoyoofi/headscale-ui/tree/main)          |
| Panescale               | [panescale.dalby.ts.net](https://panescale.dalby.ts.net/)                                    | [pleahmacaka `main`](https://github.com/pleahmacaka/tailnet/tree/main/apps/panescale)  |

The gateway provisions its bearer through the local Headscale CLI and replaces it on restart. The browser and app processes use placeholders. Each backend has its own Unix listener and service user, with access to the gateway's API socket. Headplane uses its proxy-auth flow. Panel issues its own normal admin session to the owner. HeadControl seeds its fixed connection at startup. Prometheus probes console liveness and authenticated upstream health on loopback.

The gateway provides Yoofi's owner session check. Its upstream account settings are disabled. Panescale runs its Headscale client through the gateway socket with local tailscaled access disabled. Headscale WebUI uses `fap` for node names, matching Headscale's DNS configuration.

Headscale loads policy from a Nix-managed file. The API can read and validate policy. A policy save returns HTTP 400. Make persistent policy changes in [`../headscale.nix`](../headscale.nix). The consoles also lack Headscale config files, Docker or Kubernetes access, and an agent for Headplane SSH. The pinned Headscale main lacks Panel's baseline running-config endpoint and Headscale-UI's node-owner reassignment endpoint. Owner actions that create users, change nodes or mint keys affect the shared server immediately.

Register the Tailscale services and apply their access policy before deploying `core.oracldn`. The URLs require a device allowed by `group:kradalby`. [Tailscale service declarations](https://github.com/kradalby/infrastructure/blob/main/tailscale/services.tf)

## Updates and local checks

```sh
tack look headscale-uis headscale
tack update headscale-uis headscale
nix build --max-jobs 1 --cores 2 .#checks.x86_64-linux.headscale-uis
nix eval --raw .#nixosConfigurations.core-oracldn.config.system.build.toplevel.drvPath
```

The VM check starts the production systemd units with disposable Headscale state. Chromium opens each UI in a fresh session. The check covers shared user and route changes, policy validation, origin isolation, local health probes and key rotation.

Refresh mismatched dependency hashes in `hashes.json` from the Nix build output. Headplane uses its upstream package's pnpm hash. Review the integration patches whenever a source moves. HeadControl’s vendored browser scripts have fixed URLs in `.tack/pins.toml`. Use `tack update --accept headcontrol-htmx headcontrol-lucide` after changing those URLs. Check Headscale main before updating it. Headscale plans to remove `/api/v1` in 0.33. [Headscale API reference](https://headscale.net/development/ref/api/)

## Exclusions

Activity is based on branch commit history over the year ending 2026-12-04. The [stable UI list](https://headscale.net/stable/ref/integration/web-ui/) and [development UI list](https://headscale.net/development/ref/integration/web-ui/) supplied the initial candidates. The suite also includes active HTTP clients found outside those lists.

- HeadscaleUi, Ouroboros and Unraid Headscale Admin each have a single branch with no commits in the activity window. Ouroboros also targets self-service. [HeadscaleUi](https://github.com/simcu/headscale-ui/branches) · [Ouroboros](https://github.com/yellowsink/ouroboros/branches) · [Unraid Headscale Admin](https://github.com/ich777/unraid-headscale-admin/branches)
- Headscale Console runs a WASM Tailscale client for browser SSH, VNC and RDP. Its listed repository has no `/api/v1` admin client. [Headscale Console](https://github.com/rickli-cloud/headscale-console/blob/main/docs/architecture.md)
- Headscale Manager is active and calls `/api/v1`. Its Android-first startup invokes native notifications and pins Workmanager 0.9.0+3. ACL tools call native `dart:io` APIs. Its README lists Web as a Flutter target. A usable browser build of these paths was not established. [Headscale Manager](https://github.com/hkdone/headscalemanager/tree/21d65b1ef19c4b37b4a9c7ee76e5183dca50453f) · [Workmanager 0.9.0+3](https://pub.dev/packages/workmanager/versions/0.9.0+3)

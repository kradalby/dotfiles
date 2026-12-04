# Headscale test consoles

`core.oracldn` runs these consoles against the same Headscale database. The login boundary is the owner-only Tailscale service grant in the companion infrastructure repo. The VIPs terminate HTTPS and forward to separate private Unix sockets. The consoles use the fixed Headscale HTTP listener on `127.0.0.1:8080`.

| Console                 | HTTPS entry point                                                                            | Source branch                                                                          |
| ----------------------- | -------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------- |
| Headscale-UI            | [headscale-ui.dalby.ts.net/web/](https://headscale-ui.dalby.ts.net/web/)                     | [gurucomputing `master`](https://github.com/gurucomputing/headscale-ui/tree/master)    |
| Headplane               | [headplane.dalby.ts.net/admin/](https://headplane.dalby.ts.net/admin/)                       | [tale `main`](https://github.com/tale/headplane/tree/main)                             |
| Headscale-Admin         | [headscale-admin.dalby.ts.net/admin/](https://headscale-admin.dalby.ts.net/admin/)           | [GoodiesHQ `dev`](https://github.com/GoodiesHQ/headscale-admin/tree/dev)               |
| Headscale Piying        | [headscale-piying.dalby.ts.net/dashboard/](https://headscale-piying.dalby.ts.net/dashboard/) | [wszgrcy `master`](https://github.com/wszgrcy/headscale-piying/tree/master)            |
| HeadControl             | [headcontrol.dalby.ts.net](https://headcontrol.dalby.ts.net/)                                | [ahmadzip `main`](https://github.com/ahmadzip/HeadControl/tree/main)                   |
| Headscale Panel         | [headscale-panel.dalby.ts.net/panel/](https://headscale-panel.dalby.ts.net/panel/)           | [headscale-panel `feat-0.30`](https://github.com/headscale-panel/panel/tree/feat-0.30) |
| MunMunMiao Headscale UI | [headscale-munmun.dalby.ts.net](https://headscale-munmun.dalby.ts.net/)                      | [MunMunMiao `main`](https://github.com/MunMunMiao/headscale-ui/tree/main)              |

The gateway provisions its bearer through the local Headscale CLI and replaces it on restart. The browser and app processes use placeholders. Each backend has its own Unix listener and service user, with access to the gateway's API socket. Headplane uses its proxy-auth flow. Panel issues its own normal admin session to the owner. HeadControl seeds its fixed connection at startup. Prometheus probes console liveness and authenticated upstream health on loopback.

Headscale loads policy from a Nix-managed file. The API can read and validate policy. A policy save returns HTTP 400. Make persistent policy changes in [`../headscale.nix`](../headscale.nix). The consoles also lack Headscale config files, Docker or Kubernetes access, and an agent for Headplane SSH. The pinned Headscale main lacks Panel's baseline running-config endpoint and Headscale-UI's node-owner reassignment endpoint. Owner actions that create users, change nodes or mint keys affect the shared server immediately.

## Updates and local checks

```sh
tack look headscale-uis
tack update headscale-uis
nix build --max-jobs 1 --cores 2 .#checks.x86_64-linux.headscale-ui-gateway
nix build --max-jobs 1 --cores 2 .#checks.x86_64-linux.headscale-ui-browser
nix eval --raw .#nixosConfigurations.core-oracldn.config.system.build.toplevel.drvPath
```

Refresh mismatched dependency hashes in `hashes.json` from the Nix build output. Headplane uses its upstream package's pnpm hash. Review the integration patches whenever a source moves. HeadControl’s vendored browser scripts have fixed URLs in `.tack/pins.toml`. Use `tack update --accept headcontrol-htmx headcontrol-lucide` after changing those URLs. Check Headscale main before updating it. Headscale plans to remove `/api/v1` in 0.33. [Headscale API reference](https://headscale.net/development/ref/api/)

## Exclusions

Activity is based on branch commit history over the year ending 2026-12-04. The [stable UI list](https://headscale.net/stable/ref/integration/web-ui/) and [development UI list](https://headscale.net/development/ref/integration/web-ui/) supplied the candidates.

- HeadscaleUi, Ouroboros and Unraid Headscale Admin each have a single branch with no commits in the activity window. Ouroboros also targets self-service. [HeadscaleUi](https://github.com/simcu/headscale-ui/branches) · [Ouroboros](https://github.com/yellowsink/ouroboros/branches) · [Unraid Headscale Admin](https://github.com/ich777/unraid-headscale-admin/branches)
- Headscale Console runs a WASM Tailscale client for browser SSH, VNC and RDP. Its listed repository has no `/api/v1` admin client. [Headscale Console](https://github.com/rickli-cloud/headscale-console/blob/main/docs/architecture.md)
- Headscale Manager is active and calls `/api/v1`. Its Android-first startup invokes native notifications and pins Workmanager 0.9.0+3. ACL tools call native `dart:io` APIs. Its README lists Web as a Flutter target. A usable browser build of these paths was not established. [Headscale Manager](https://github.com/hkdone/headscalemanager/tree/21d65b1ef19c4b37b4a9c7ee76e5183dca50453f) · [Workmanager 0.9.0+3](https://pub.dev/packages/workmanager/versions/0.9.0+3)

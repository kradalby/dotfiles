# Splash on kratail2

Run `splashctl` as the logged-in user, without sudo.

- `splashctl pause` unloads the model until the next login or LaunchAgent reload.
- `splashctl stop` keeps it off across logins and reloads.
- `splashctl start` and `splashctl resume` both clear either state and start the service.
- `splashctl status` shows the requested pause or stop, otherwise the launchd state.

Pausing or stopping interrupts active requests and releases model memory.
The proxy stays up. Startup checks the pinned files before serving requests.
Check readiness with `curl -fsS http://127.0.0.1:11435/v1/models`.
From an authorized tailnet client, use `https://ollama.dalby.ts.net/v1/models`.

Interrupted downloads resume across restarts and rollbacks. After a successful
sync, Splash removes partial downloads last attempted more than a week ago.

## Monitoring

The personal Mac, `krair`, checks `https://ollama.dalby.ts.net/splash-health`
and reports to Pushgateway over the personal tailnet. This exercises the same
route as remote clients even when the work Mac uses its work account.
The proxy returns the model list, `idle` during a pause or stop, or `syncing`
during model setup. A sleeping server is unavailable to awake clients.

Only fresh probes can report model failure or a stalled sync. Intentional stops
suppress both alerts. A separate alert tracks missing reports from `krair`.
Check `~/Library/Logs/splash-health.log` there and
`~/Library/Application Support/Splash Service/splash.log` on `kratail2`.

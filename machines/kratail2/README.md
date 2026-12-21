# Splash on kratail2

Run `splashctl` as the logged-in user, without sudo.

- `splashctl pause` unloads the model until the next login or LaunchAgent reload.
- `splashctl resume` starts it again.
- `splashctl stop` keeps it off across logins and reloads.
- `splashctl start` clears either state and starts the service.
- `splashctl status` shows the requested pause or stop, otherwise the launchd state.

Pausing or stopping interrupts active requests and releases model memory.
The proxy stays up. Startup checks the pinned files before serving requests.
Check readiness with `curl -fsS http://127.0.0.1:11435/v1/models`.
From an authorized tailnet client, use `https://ollama.dalby.ts.net/v1/models`.

The health agent checks the model ID through the local proxy and pushes the result
to Pushgateway. Intentional stops and pauses suppress model failure alerts.

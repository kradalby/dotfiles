# Rex rollout

The `Rex snapshot` workflow checks the upstream snapshot channel daily. It
opens a draft when the pin changes, then dispatches the ARM and Darwin cache
builds. Review the pin and CI before deployment.

On NixOS, `ac` talks to the system-managed login server over its Unix socket
using the caller's UID. The login server starts the account server when needed.
On `kradalby-llm`, Home Manager starts the account server. `ac` disables
implicit startup in both cases.

After an approved deployment, run `bash pkgs/scripts/rex-rollout.sh`. Pass
host names to verify a subset. Run from a machine that can SSH to the NixOS
root accounts and to `ubuntu@kradalby-llm`. The report compares upstream,
the pin, the installed CLI, and live login or account processes. Any mismatch
or unreachable host exits nonzero. GUI app versions are separate from the Nix
server rollout.

A login service upgrade can preserve old account servers. Retire those servers
in an approved maintenance window, then rerun the rollout check. On the first
migration, refresh Home Manager's standing unit before a reboot so the prior
unit cannot start Rex ahead of the new configuration.

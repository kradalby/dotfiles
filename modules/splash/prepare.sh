#!/usr/bin/env bash
# A full stop survives login. A pause ends when launchd loads the agent again.
if [[ -f "${state:?}/stopped" ]]; then exit 0; fi
rm -f "$state/paused"
touch "$state/syncing"
trap 'rm -f "$state/syncing"' EXIT
"${sync:?}"
rm -f "$state/syncing"
trap - EXIT

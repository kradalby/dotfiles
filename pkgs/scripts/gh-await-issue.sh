#!/usr/bin/env bash
# gh-await-issue <owner/repo>: block until issues newer than the last seen one
# exist, print their numbers, exit. Exiting (not streaming) lets an agent run it
# in the background and wake only when there is work.
set -euo pipefail

repo="${1:?usage: gh-await-issue <owner/repo>}"
interval="${GH_AWAIT_INTERVAL:-120}"
state="${XDG_STATE_HOME:-$HOME/.local/state}/gh-await-issue/${repo//\//_}"
mkdir -p "${state%/*}"

list() {
  gh api "repos/$repo/issues?state=all&sort=created&direction=desc&per_page=50" --jq "$1"
}

# First run starts from now, not from the backlog.
[[ -s "$state" ]] || list '[.[].number] | max' >"$state"

seen=$(<"$state")
while :; do
  # shortcut: state advances when printed, not when handled; a crash mid-triage drops those issues.
  if new=$(list "[.[] | select(.pull_request == null and .number > $seen) | .number] | sort | .[]") && [[ -n "$new" ]]; then
    echo "$new"
    tail -n1 <<<"$new" >"$state"
    exit 0
  fi
  sleep "$interval"
done

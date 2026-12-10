#!/usr/bin/env bash
# gh-await-ci <owner/repo>: block until CI failures worth a look exist, print
# them, exit. One query scans every workflow, branch and PR; logs are fetched
# only for failures not seen before.
#
# Output, tab separated: kind, key, where and run count, latest run URL.
#   main    a run on the default branch failed (push, schedule, dispatch)
#   spread  the same key failed on SPREAD distinct PRs within WINDOW days
# key is the failing Go test, else workflow/job.
set -euo pipefail

repo="${1:?usage: gh-await-ci <owner/repo>}"
interval="${GH_AWAIT_INTERVAL:-300}"
spread="${GH_AWAIT_SPREAD:-2}"
window=$((${GH_AWAIT_WINDOW:-7} * 86400))
state="${XDG_STATE_HOME:-$HOME/.local/state}/gh-await-ci/${repo//\//_}"
mkdir -p "$state"
touch "$state/seen" "$state/history" "$state/signalled"
main=$(gh api "repos/$repo" --jq .default_branch)

# Fork PRs carry no PR number, so a PR is its source repo:branch.
# Failed runs from the last two days; older ones are in history already.
failed_runs() {
  gh api "repos/$repo/actions/runs?status=failure&per_page=100&created=>$(date -ud '-2 days' +%F)" \
    --jq '.workflow_runs[] | [.id, .event, .head_branch, .name, .head_repository.full_name + ":" + .head_branch, .html_url] | @tsv'
}

# keys prints what failed in one run: Go tests from the logs, else the job.
keys() {
  local run="$1" workflow="$2" jid job tests
  while IFS=$'\t' read -r jid job; do
    tests=$(gh api --allow-escape-sequences "repos/$repo/actions/jobs/$jid/logs" 2>/dev/null |
      sed 's/\x1b\[[0-9;]*m//g' |
      awk '/--- FAIL: Test/ { match($0, /--- FAIL: Test[A-Za-z0-9_]+/); print substr($0, RSTART + 10, RLENGTH - 10); next }
           /running tests:/ { t = 1; next }
           t && /Test[A-Za-z0-9_]+ \(/ { match($0, /Test[A-Za-z0-9_]+/); print substr($0, RSTART, RLENGTH); next }
           { t = 0 }' | sort -u) || true
    if [[ -n "$tests" ]]; then echo "$tests"; else echo "$workflow/$job"; fi
  done < <(gh api "repos/$repo/actions/runs/$run/jobs?filter=latest&per_page=100" \
    --jq '.jobs[] | select(.conclusion == "failure") | [.id, .name] | @tsv')
}

# First run starts from now, not from the backlog.
if [[ ! -s "$state/seen" ]]; then
  failed_runs | cut -f1 >"$state/seen" || true
fi

while :; do
  out=""
  now=$(date +%s)
  for f in history signalled; do
    awk -F'\t' -v t=$((now - window)) '$1 >= t' "$state/$f" >"$state/$f.new" && mv "$state/$f.new" "$state/$f"
  done
  tail -n 2000 "$state/seen" >"$state/seen.new" && mv "$state/seen.new" "$state/seen"
  if runs=$(failed_runs); then
    while IFS=$'\t' read -r id event branch workflow src url; do
      if [[ -z "$id" ]] || grep -qx "$id" "$state/seen"; then continue; fi
      while read -r key; do
        if [[ "$branch" == "$main" && "$event" != pull_request* ]]; then
          out+="main	$key	$event	$url"$'\n'
        elif [[ "$event" == pull_request* ]]; then
          printf '%s\t%s\t%s\n' "$now" "$key" "$src" >>"$state/history"
          hits=$(awk -F'\t' -v k="$key" -v t=$((now - window)) '$1 >= t && $2 == k { print $3 }' "$state/history" | sort -u | paste -sd, -)
          if [[ $(tr ',' '\n' <<<"$hits" | wc -l) -ge "$spread" ]] &&
            ! awk -F'\t' -v k="$key" -v t=$((now - window)) '$1 >= t && $2 == k { f = 1 } END { exit !f }' "$state/signalled"; then
            printf '%s\t%s\n' "$now" "$key" >>"$state/signalled"
            out+="spread	$key	PRs $hits	$url"$'\n'
          fi
        fi
      done < <(keys "$id" "$workflow")
      echo "$id" >>"$state/seen"
    done <<<"$runs"
  fi
  if [[ -n "$out" ]]; then
    # One line per kind and key: how many runs, the latest one.
    printf '%s' "$out" | awk -F'\t' -v OFS='\t' '{ k = $1 OFS $2; n[k]++; w[k] = $3; if (!(k in u)) u[k] = $4 }
      END { for (k in n) print k, w[k] " x" n[k], u[k] }' | sort
    exit 0
  fi
  sleep "$interval"
done

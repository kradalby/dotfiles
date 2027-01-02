#!/usr/bin/env bash
# Waits until the checks of a PR end, or it leaves draft, prints it and exits.
# Only PRs whose branch is in a checkout on this host: each dev host has its own
# manager. Reads only.
set -uo pipefail

state="${XDG_STATE_HOME:-$HOME/.local/state}/watch-prs"
mkdir -p "$state"

# A draft on top of another PR waits for that one, so it is left out.
# shellcheck disable=SC2016 # $endCursor belongs to GraphQL
query='query($endCursor: String) {
  search(type: ISSUE, query: "is:pr is:open author:@me user:kradalby", first: 50, after: $endCursor) {
    pageInfo { hasNextPage endCursor }
    nodes { ... on PullRequest {
      number url title isDraft headRefName headRefOid baseRefName
      repository { name defaultBranchRef { name } }
      commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
    } }
  }
}'
# shellcheck disable=SC2016 # $checks belongs to jq
filter='.data.search.nodes[]
  | select((.isDraft and .baseRefName != .repository.defaultBranchRef.name) | not)
  | (.commits.nodes[0].commit.statusCheckRollup.state // "NONE") as $checks
  | select($checks | IN("PENDING", "EXPECTED", "NONE") | not)
  | [.repository.name, .number, .headRefName, .headRefOid[0:8], $checks,
     (if .isDraft then "draft" else "ready" end), .url, .title] | @tsv'

while :; do
  found=
  while IFS=$'\t' read -r repo number branch sha checks draft url title; do
    git -C "${GIT_ROOT:-$HOME/git}/$repo" show-ref --quiet "refs/heads/$branch" 2>/dev/null || continue
    now="$sha $checks $draft"
    file="$state/$repo-$number"
    [[ "$(cat "$file" 2>/dev/null)" != "$now" ]] || continue
    echo "$now" >"$file"
    echo "$url $now $title"
    found=1
  done < <(gh api graphql --paginate -f query="$query" --jq "$filter" 2>/dev/null)
  [[ -z "$found" ]] || exit 0
  sleep 120
done

#!/usr/bin/env bash
# What a tab shows decides if the session manager hears of it.
set -euo pipefail

expect() {
  local got
  got=$(bash "$1" classify <<<"$3")
  # shellcheck disable=SC2053 # $2 is a pattern
  [[ "$got" == $2 ]] || {
    echo "want $2, got $got for: $3" >&2
    exit 1
  }
}

expect "$1" 'ASKS *' $'  │ Merge it?\n  ❯ 1. Merge\n    2. Wait\n  enter to select'
expect "$1" 'working' $'● Building\n✻ Baking… (3m · esc to interrupt)\n❯ '
expect "$1" 'working' $'✻ Waiting for 1 background agent to finish\n❯ '
expect "$1" 'STOPPED done 1:50 PM' $'● All checks passed.\n✻ Baked for 1m 37s · done 1:50 PM\n❯ '
expect "$1" 'LIMIT' "You've hit your weekly limit"

# The cursor on another option is the same question.
first=$(bash "$1" classify <<<$'  ❯ 1. Merge\n    2. Wait')
second=$(bash "$1" classify <<<$'    1. Merge\n  ❯ 2. Wait')
[[ "$first" == "$second" ]]

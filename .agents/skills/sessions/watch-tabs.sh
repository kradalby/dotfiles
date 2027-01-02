#!/usr/bin/env bash
# Waits until an agent tab on this host asks something or stops, prints the end
# of its screen and exits. Reads only.
set -uo pipefail

# classify names what the screen on stdin shows.
classify() {
  local text end
  text=$(grep -v '^[[:space:]]*$' | tail -45)
  end=$(tail -14 <<<"$text")
  if grep -qE "You've hit your .*limit" <<<"$end"; then
    echo "LIMIT"
  elif grep -qE '^ *│? *❯ [0-9]\. |enter to select|Do you want to proceed' <<<"$text"; then
    # The sum tells a new question from the same one with the cursor moved.
    echo "ASKS $(grep -E '^ *│? *❯? *[0-9]\. ' <<<"$text" | tr -d '❯ ' | cksum | cut -d' ' -f1)"
  elif grep -qE 'esc to interrupt|still running|background (agent|task)|· [0-9]+ (shell|monitor)' <<<"$end"; then
    echo "working"
  else
    echo "STOPPED $(grep -oE 'done .*[0-9]+:[0-9]+ [AP]M' <<<"$text" | tail -1)"
  fi
}

if [[ "${1:-}" == classify ]]; then
  classify
  exit
fi

state="${XDG_STATE_HOME:-$HOME/.local/state}/watch-tabs"
mkdir -p "$state"
declare -A seen

while :; do
  found=
  while IFS=$'\t' read -r session label block; do
    [[ "$block" != "${REX_BLOCK:-}" ]] || continue
    screen=$(rex capture -s "$session" -b "$block" --trim 2>/dev/null) || continue
    [[ -n "$screen" ]] || continue
    now=$(classify <<<"$screen")
    file="$state/${block#block:}"
    old=$(cat "$file" 2>/dev/null)
    # Two equal looks, because a screen can be caught halfway through a redraw.
    if [[ "${seen[$block]:-}" == "$now" && "$old" != "$now" ]]; then
      echo "$now" >"$file"
      # A first look at a stopped tab is no change.
      if [[ "$now" != working && ! (-z "$old" && "$now" == STOPPED*) ]]; then
        echo "=== $label: $now ($block)"
        grep -v '^[[:space:]]*$' <<<"$screen" | tail -30 | cut -c1-240
        found=1
      fi
    fi
    seen[$block]=$now
  done < <(
    rex ls --json | jq -r '.sessions[].session_id' | while read -r id; do
      rex window ls -s "$id" --json |
        jq -r --arg id "$id" '.windows[] | .label as $l | .layers[].blocks[] | [$id, $l, .block_id] | @tsv'
    done 2>/dev/null
  )
  [[ -z "$found" ]] || exit 0
  sleep 30
done

#!/usr/bin/env bash
# Prune stale entries from /tmp. Dry-run by default; lsof guard skips live state.
# writeShellApplication injects `set -e -u -o pipefail`; we relax errexit and
# pipefail because lsof / du / find legitimately return nonzero on root-owned
# dirs an unprivileged user cannot read. Errors are handled explicitly.
set +o errexit +o pipefail
set -o nounset

DIR_PATTERNS=(
  'nix-shell.*'
  'nix-build-*'
  'nix-develop-*'
  'auth-agent*'
  'claude-*'
  'commit-stash'
  'go-build*'
  'go-test-*'
  'go-link-*'
  'gopls-*'
  '_home_*'
  'hs-*'
  'integration-*'
  'headscale-*'
  'tmp.*'
  'org.chromium.*'
  'TemporaryDirectory.*'
  'Test*'
  'pyright-*'
  'uv-*'
)

FILE_PATTERNS=(
  '*.log'
  '*.tsv'
  '*.json'
  '*.txt'
  '*.md'
  '*.sh'
  '*.swift'
  '*.sql'
  '*.sql.*'
  '*.awk'
  '*.bak'
  '*.out'
  '*.err'
  '.*-*.so'
)

SKIP_PATTERNS=(
  '.X11-unix'
  '.ICE-unix'
  '.font-unix'
  '.XIM-unix'
  'systemd-private-*'
  'claude-[0-9]*'
)

SCRATCH_ONLY=0
OVERFLOW_DAYS=
EXECUTE=0
AGE_MIN=20
SESSION_AGE_MIN=480
FULL_PCT=90
VERBOSE=0
USE_LSOF=1

usage() {
  cat <<EOF
tmp-cleanup — prune stale entries from /tmp.

USAGE
  tmp-cleanup [-y|--execute] [-d MINUTES] [-s MINUTES] [-o DAYS] [-f PERCENT]
              [--scratch-only] [-v] [--no-lsof] [-h|--help]

OPTIONS
  -y, --execute    actually delete (default: dry-run)
  -d MINUTES       age threshold in minutes (default: 20)
  -s MINUTES       claude session-scratch threshold (default: 480)
  -o DAYS          also prune tasks under ~/.cache/tmp idle this long (default: off)
  --scratch-only   skip /tmp and its fullness check, clean only tasks (default: 7 days)
  -f PERCENT       exit 3 if /tmp is still this full afterwards (default: 90)
  -v               verbose: also list KEEP entries
  --no-lsof        skip lsof guard (NOT recommended)
  -h, --help       this help

WHAT GETS REMOVED (when older than threshold AND not held open by lsof)
  Directories:
$(printf '    %s\n' "${DIR_PATTERNS[@]}")
  Files (top-level only):
$(printf '    %s\n' "${FILE_PATTERNS[@]}")

  Claude session scratch (older than -s AND no open fd):
    /tmp/claude-<pid>/<project>/<session-uuid>

  Scratch tasks (-o or --scratch-only, older than threshold AND no open fd):
    ~/.cache/tmp/<task> (always keep trees containing .git)

NEVER TOUCHED (regardless of age or pattern)
$(printf '    %s\n' "${SKIP_PATTERNS[@]}")

SAFETY
  Default mode is dry-run; pass -y to actually delete.
  lsof guard skips any path with an open file descriptor — it is the
  real safety net, not the age threshold. Use --no-lsof at your peril.
  Trees holding a git repo with unsaved work stay and report [DIRTY]: uncommitted
  changes, commits on no remote in a clone, or a repo git cannot read.

EXIT CODES
  0  clean, /tmp below -f
  1  one or more removals failed
  3  /tmp still at or above -f percent — the caller is still blocked

EXAMPLES
  tmp-cleanup                  # preview what would go
  tmp-cleanup -y               # actually clean
  tmp-cleanup -d 1440 -v       # one-day threshold, verbose
  tmp-cleanup -y -s 240        # also drop session scratch idle 4h+
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    -y | --execute) EXECUTE=1 ;;
    -d)
      shift
      [ $# -gt 0 ] || {
        echo "tmp-cleanup: -d needs a value" >&2
        exit 2
      }
      AGE_MIN="$1"
      ;;
    -s)
      shift
      [ $# -gt 0 ] || {
        echo "tmp-cleanup: -s needs a value" >&2
        exit 2
      }
      SESSION_AGE_MIN="$1"
      ;;
    -o)
      shift
      [ -n "${1:-}" ] || {
        echo "tmp-cleanup: -o needs a value" >&2
        exit 2
      }
      OVERFLOW_DAYS="$1"
      ;;
    -f)
      shift
      [ $# -gt 0 ] || {
        echo "tmp-cleanup: -f needs a value" >&2
        exit 2
      }
      FULL_PCT="$1"
      ;;
    --scratch-only) SCRATCH_ONLY=1 ;;
    -v) VERBOSE=1 ;;
    --no-lsof) USE_LSOF=0 ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      echo "tmp-cleanup: unknown arg: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
  shift
done

case "$AGE_MIN" in
  '' | *[!0-9]*)
    echo "tmp-cleanup: -d needs a non-negative integer (minutes), got: $AGE_MIN" >&2
    exit 2
    ;;
esac

case "$SESSION_AGE_MIN" in
  '' | *[!0-9]*)
    echo "tmp-cleanup: -s needs a non-negative integer (minutes), got: $SESSION_AGE_MIN" >&2
    exit 2
    ;;
esac

if [ -z "$OVERFLOW_DAYS" ]; then
  OVERFLOW_DAYS=0
  [ "$SCRATCH_ONLY" -eq 1 ] && OVERFLOW_DAYS=7
fi
case "$OVERFLOW_DAYS" in
  '' | *[!0-9]*)
    echo "tmp-cleanup: -o needs a non-negative integer (days), got: $OVERFLOW_DAYS" >&2
    exit 2
    ;;
esac

case "$FULL_PCT" in
  '' | *[!0-9]*)
    echo "tmp-cleanup: -f needs a non-negative integer (percent), got: $FULL_PCT" >&2
    exit 2
    ;;
esac

match_any() {
  local name=$1
  shift
  local p
  for p in "$@"; do
    # shellcheck disable=SC2254
    case "$name" in $p) return 0 ;; esac
  done
  return 1
}

is_old() {
  local found
  found=$(find "$1" -maxdepth 0 -mmin +"$AGE_MIN" -print 2>/dev/null || true)
  [ -n "$found" ]
}

declare -A BUSY_NAMES=()
declare -A BUSY_PATHS=()
if [ "$USE_LSOF" -eq 1 ]; then
  # One bulk lsof pass; bucket each held /tmp path by its top-level name.
  # A partial enumeration cannot prove any unlisted path is safe to delete.
  # -w: docker hosts always warn about overlay and nsfs mounts lsof cannot stat.
  # Names come from /proc, so those warnings hide no open file.
  if ! lsof_output=$(lsof -w -F n) || [[ "$lsof_output" != p[0-9]* ]]; then
    echo "tmp-cleanup: incomplete lsof enumeration; refusing cleanup" >&2
    exit 1
  fi

  # Not a here-string: bash spools a large one to a file in /tmp, and when /tmp
  # is full the loop never runs, so every open file reads as idle.
  while IFS= read -r line; do
    # Darwin reports physical paths even when callers use the /tmp alias.
    case "$line" in
      n/private/tmp/*) path="/tmp/${line#n/private/tmp/}" ;;
      n/tmp/*) path=${line#n} ;;
      n"$HOME"/.cache/tmp/*)
        [ "$OVERFLOW_DAYS" -gt 0 ] && BUSY_PATHS["${line#n}"]=1
        continue
        ;;
      *) continue ;;
    esac
    BUSY_PATHS["$path"]=1
    name=${path#/tmp/}
    name=${name%%/*}
    [ -n "$name" ] && BUSY_NAMES["$name"]=1
  done < <(printf '%s\n' "$lsof_output")
fi

is_busy() {
  [ "$USE_LSOF" -eq 1 ] || return 1
  [ -n "${BUSY_NAMES["${1##*/}"]+x}" ]
}

busy_under() {
  # True if any held fd is $1 itself or below it. Matching $1 exactly matters:
  # lsof reports a process cwd, and a shell sitting in the directory holds it.
  [ "$USE_LSOF" -eq 1 ] || return 1
  [ "${#BUSY_PATHS[@]}" -gt 0 ] || return 1
  local p
  for p in "${!BUSY_PATHS[@]}"; do
    case "$p" in "$1" | "$1"/*) return 0 ;; esac
  done
  return 1
}

has_recent_write() {
  # Age of a session tree is the newest mtime anywhere inside, never the
  # directory's own: a live session writing only into tasks/ leaves its own
  # mtime hours stale, and deleting on that would take out a running session.
  # -quit stops at the first hit, so this costs a match, not a full walk.
  local found
  found=$(find "$1" -mmin -"$2" -print -quit 2>/dev/null || true)
  [ -n "$found" ]
}

has_unsaved_work() {
  # Agents nest repos inside scratch, so check every .git below $1. A clone's
  # commits die with it; a worktree's live in its main repo. Unreadable counts
  # as unsaved, because nothing then proves there is nothing to lose.
  [ -d "$1" ] || return 1
  local dotgit repo status
  while IFS= read -r dotgit; do
    repo=${dotgit%/.git}
    status=$(git --no-optional-locks -C "$repo" status --porcelain 2>/dev/null) || return 0
    [ -z "$status" ] || return 0
    [ -f "$dotgit" ] ||
      [ -z "$(git -C "$repo" log -1 --branches --not --remotes --format=%h 2>/dev/null)" ] ||
      return 0
  done < <(find "$1" -name .git -prune -print 2>/dev/null)
  return 1
}

get_size() {
  # Sets size_b (integer bytes) and size_h (human readable) for $1
  # via a single du call rather than separate -sh/-sb passes.
  # Disk usage, not apparent size: sparse test fixtures make -sb report tens of
  # gigabytes for a tree that frees a few, and freed space is the whole point.
  size_b=$(du -s --block-size=1 "$1" 2>/dev/null | awk '{print $1}')
  case "$size_b" in '' | *[!0-9]*) size_b=0 ;; esac
  size_h=$(numfmt --to=iec "$size_b" 2>/dev/null) || size_h="?"
}

emit() {
  # Buffer one report line keyed by size. When /tmp is full the useful question
  # is what is big, so the whole report is sorted by size at the end rather
  # than streamed in filesystem order.
  REPORT+=("$1"$'\t'"$(printf '%-9s%-55s (%s)' "[$2]" "$3" "$4")")
}

prune() {
  # Remove (or, in dry-run, account for) $1. Expects get_size already called.
  if has_unsaved_work "$1"; then
    emit "$size_b" DIRTY "$1" "unsaved work, $size_h"
    kept=$((kept + 1))
    return
  fi
  if [ "$EXECUTE" -eq 1 ]; then
    # Go's module cache is read-only, and rm cannot empty such a directory.
    find "$1" -xdev -type d ! -perm -u+wx -exec chmod u+rwx {} + 2>/dev/null
    if rm -rf --one-file-system -- "$1" 2>/dev/null; then
      emit "$size_b" RM "$1" "$size_h"
      removed=$((removed + 1))
      freed=$((freed + size_b))
    else
      printf '[ERR]    %-55s (rm failed)\n' "$1" >&2
      errors=$((errors + 1))
    fi
  else
    emit "$size_b" DRY "$1" "$size_h"
    removed=$((removed + 1))
    freed=$((freed + size_b))
  fi
}

removed=0
freed=0
busy=0
kept=0
errors=0
REPORT=()

shopt -s nullglob dotglob

for path in /tmp/*; do
  [ "$SCRATCH_ONLY" -eq 0 ] || break
  [ -e "$path" ] || continue
  name=${path##*/}

  if match_any "$name" "${SKIP_PATTERNS[@]}"; then
    [ "$VERBOSE" -eq 1 ] && emit 0 KEEP "$path" "skip-list"
    kept=$((kept + 1))
    continue
  fi

  # Sticky /tmp: rm of another user's entry can only fail and report an error.
  if [ ! -O "$path" ]; then
    [ "$VERBOSE" -eq 1 ] && emit 0 KEEP "$path" "not ours"
    kept=$((kept + 1))
    continue
  fi

  hit=0
  if [ -d "$path" ] && match_any "$name" "${DIR_PATTERNS[@]}"; then hit=1; fi
  if [ -f "$path" ] && match_any "$name" "${FILE_PATTERNS[@]}"; then hit=1; fi

  if [ "$hit" -eq 0 ]; then
    [ "$VERBOSE" -eq 1 ] && emit 0 KEEP "$path" "no pattern"
    kept=$((kept + 1))
    continue
  fi

  if ! is_old "$path"; then
    [ "$VERBOSE" -eq 1 ] && emit 0 KEEP "$path" "younger than ${AGE_MIN}m"
    kept=$((kept + 1))
    continue
  fi

  if is_busy "$path"; then
    get_size "$path"
    emit "$size_b" BUSY "$path" "open fd, $size_h"
    busy=$((busy + 1))
    continue
  fi

  get_size "$path"
  prune "$path"
done

# Claude session scratch: /tmp/claude-<pid>/<project>/<session-uuid>.
#
# The claude-<pid> root stays on the skip list, because a live session needs its
# parent. The session directories under it are ordinary scratch, and are the
# only thing in /tmp that grows without bound, so without this pass a full
# tmpfs has no recovery short of rm -rf by hand.
#
# Age here is a backstop only — a session idle waiting for its user writes
# nothing at all — so lsof is the real guard, and it must match per path: the
# top-level bucket would call the whole tree busy over one sibling's fd. The
# default threshold is eight hours rather than the 20 minutes that suits build
# scratch, because -d answers "this build artefact is finished" and -s answers
# "nobody is using this session".
for sess in /tmp/claude-[0-9]*/*/*; do
  [ "$SCRATCH_ONLY" -eq 0 ] || break
  [ -d "$sess" ] || continue

  if busy_under "$sess"; then
    get_size "$sess"
    emit "$size_b" BUSY "$sess" "open fd, $size_h"
    busy=$((busy + 1))
    continue
  fi

  if has_recent_write "$sess" "$SESSION_AGE_MIN"; then
    [ "$VERBOSE" -eq 1 ] && emit 0 KEEP "$sess" "written within ${SESSION_AGE_MIN}m"
    kept=$((kept + 1))
    continue
  fi

  get_size "$sess"
  prune "$sess"
done

# Treat each task as a unit. Descending into a live task can delete its inputs.
scratch="$HOME/.cache/tmp"
if [ "$OVERFLOW_DAYS" -gt 0 ] && [ -d "$scratch" ] && [ ! -L "$scratch" ]; then
  for dir in "$scratch"/*; do
    [ -d "$dir" ] && [ ! -L "$dir" ] && [ -O "$dir" ] || continue
    if busy_under "$dir"; then
      get_size "$dir"
      emit "$size_b" BUSY "$dir" "open fd, $size_h"
      busy=$((busy + 1))
      continue
    fi
    # Keep even clean worktrees: removing one behind Git leaves stale metadata.
    if ! reason=$(find "$dir" \( -name .git -o -mmin "-$((OVERFLOW_DAYS * 1440))" \) -print -quit); then
      echo "tmp-cleanup: cannot inspect $dir" >&2
      errors=$((errors + 1))
    elif [ -n "$reason" ]; then
      if [ "$VERBOSE" -eq 1 ]; then
        get_size "$dir"
        why="written within ${OVERFLOW_DAYS}d"
        [ "${reason##*/}" = .git ] && why="Git checkout"
        emit "$size_b" KEEP "$dir" "$why, $size_h"
      fi
      kept=$((kept + 1))
    else
      get_size "$dir"
      prune "$dir"
    fi
  done
fi

[ "${#REPORT[@]}" -gt 0 ] && printf '%s\n' "${REPORT[@]}" | sort -t$'\t' -k1,1rn | cut -f2-

freed_h=$(numfmt --to=iec --suffix=B "$freed" 2>/dev/null || echo "${freed}B")
mode="DRY-RUN"
verb="would remove"
if [ "$EXECUTE" -eq 1 ]; then
  mode="EXECUTED"
  verb="removed"
fi

printf '\n--- %s ---\n' "$mode"
printf '%-13s %d (%s)\n' "$verb:" "$removed" "$freed_h"
printf '%-13s %d\n' "busy:" "$busy"
printf '%-13s %d\n' "kept:" "$kept"
[ "$errors" -gt 0 ] && printf '%-13s %d\n' "errors:" "$errors"
if [ "$SCRATCH_ONLY" -eq 1 ]; then
  [ "$errors" -eq 0 ] || exit 1
  exit 0
fi

remaining=$(du -sh /tmp 2>/dev/null | awk '{print $1}')
used_pct=$(df --output=pcent /tmp 2>/dev/null | tail -1 | tr -dc '0-9')
case "$used_pct" in '' | *[!0-9]*) used_pct=0 ;; esac

printf '%-13s %s (%s%% full)\n' "/tmp size:" "$remaining" "$used_pct"

[ "$errors" -gt 0 ] && exit 1
# A caller cleaning to unblock a build must not read "kept: 59" as success.
if [ "$used_pct" -ge "$FULL_PCT" ]; then
  printf 'tmp-cleanup: /tmp still %s%% full (threshold %s%%)\n' "$used_pct" "$FULL_PCT" >&2
  exit 3
fi
exit 0

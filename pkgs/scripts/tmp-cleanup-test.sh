#!/usr/bin/env bash
# Run destructive paths only against a private copy of /tmp.
set -euo pipefail

SCRIPT=${1:-$(dirname "$0")/tmp-cleanup.sh}
ROOT=$(mktemp -d)
trap 'rm -rf -- "$ROOT"' EXIT
mkdir -p "$ROOT/tmp" "$ROOT/bin"
sed "s@/tmp@$ROOT/tmp@g; s@\.cache$ROOT/tmp@.cache/tmp@g" "$SCRIPT" >"$ROOT/cleanup.sh"

cat >"$ROOT/bin/lsof" <<'MOCK'
#!/usr/bin/env bash
printf '%s' "${LSOF_OUTPUT:-}"
printf '%s' "${LSOF_ERRORS:-}" >&2
exit "${LSOF_STATUS:-0}"
MOCK
sed -i "1c#!$BASH" "$ROOT/bin/lsof"
chmod +x "$ROOT/bin/lsof"
export PATH="$ROOT/bin:$PATH"

mkdir -p "$ROOT/tmp/nix-build-idle"
touch -d '2 days ago' "$ROOT/tmp/nix-build-idle"
for failure in fatal partial empty; do
  export LSOF_STATUS=0 LSOF_ERRORS='' LSOF_OUTPUT=$'p1\nn/somewhere\n'
  case "$failure" in
    fatal) LSOF_STATUS=127 LSOF_ERRORS='lsof unavailable' LSOF_OUTPUT='' ;;
    partial) LSOF_STATUS=1 LSOF_OUTPUT=$'p1\nn/tmp/unrelated\n' ;;
    empty) LSOF_OUTPUT='' ;;
  esac
  rc=0
  out=$(bash "$ROOT/cleanup.sh" -y 2>&1) || rc=$?
  [[ $rc == 1 && -d "$ROOT/tmp/nix-build-idle" && "$out" == *'refusing cleanup'* ]]
  echo "ok   $failure enumeration refuses deletion"
done

export LSOF_STATUS=0 LSOF_OUTPUT=$'p1\nn/somewhere\n'
export LSOF_ERRORS=$'lsof: WARNING: can\'t stat() overlay file system /merged\n'
out=$(bash "$ROOT/cleanup.sh" -f 101 2>&1)
[[ "$out" == *"[DRY]    $ROOT/tmp/nix-build-idle"* ]]
echo 'ok   mount warnings do not block cleanup'

# A here-string or mktemp needs room in /tmp, which is what this tool lacks.
if grep -nE '<<<|mktemp' "$SCRIPT"; then exit 1; fi
echo 'ok   lsof handling never writes to /tmp'

session_root="$ROOT/tmp/claude-999999/-fixture"
mkdir -p "$session_root/stale/tasks" "$session_root/recent/tasks" "$session_root/busy/tasks" \
  "$ROOT/tmp/nix-build-busy"
echo x >"$session_root/stale/tasks/old.output"
echo x >"$session_root/recent/tasks/live.output"
echo x >"$session_root/busy/tasks/open.output"
touch -d '2 days ago' "$session_root/stale/tasks/old.output" "$session_root/stale/tasks" \
  "$session_root/stale" "$session_root/recent/tasks" "$session_root/recent" \
  "$session_root/busy/tasks/open.output" "$session_root/busy/tasks" "$session_root/busy" \
  "$ROOT/tmp/nix-build-busy"

git init -q "$ROOT/tmp/hs-clean"
git init -q "$ROOT/tmp/hs-dirty"
echo x >"$ROOT/tmp/hs-dirty/edit"
touch -d '2 days ago' "$ROOT/tmp/hs-clean" "$ROOT/tmp/hs-dirty"

export LSOF_STATUS=0 LSOF_ERRORS=''
# The copied script maps /private/tmp to /private<fixture>/tmp too.
for alias in '' /private; do
  LSOF_OUTPUT=$(printf 'p1\nn%s%s/nix-build-busy/open\nn%s%s/busy/tasks/open.output\n' \
    "$alias" "$ROOT/tmp" "$alias" "$session_root")
  out=$(bash "$ROOT/cleanup.sh" -s 60 -f 101)
  [[ "$out" == *"[BUSY]"* && "$out" == *"$session_root/stale"* ]]
  [[ "$out" != *"[DRY]    $session_root/recent "* ]]
  [[ "$out" != *"[DRY]    $session_root/busy "* ]]
  [[ "$out" != *"[DRY]    $ROOT/tmp/nix-build-busy "* ]]
  echo "ok   ${alias:-logical} paths protect open files and recent writes"
done

out=$(bash "$ROOT/cleanup.sh" -y -s 60 -f 101)
[[ "$out" == *"[DIRTY]  $ROOT/tmp/hs-dirty"* && -e "$ROOT/tmp/hs-dirty/edit" && ! -e "$ROOT/tmp/hs-clean" ]]
echo 'ok   uncommitted worktree survives, clean worktree goes'
[[ ! -e "$ROOT/tmp/nix-build-idle" && ! -e "$session_root/stale" ]]
[[ -d "$ROOT/tmp/nix-build-busy" && -d "$session_root/busy" && -d "$session_root/recent" ]]
echo 'ok   complete enumeration removes only stale, unused fixtures'

# Only whole, idle scratch tasks are disposable. A repository can be nested.
export HOME="$ROOT/home"
cache="$HOME/.cache"
tasks="$cache/tmp"
mkdir -p "$tasks"/{idle,live/inputs,open,broken} "$cache/yarn" "$HOME/e2e-tmp" "$ROOT/tmp/go-build-old"
git init -q "$tasks/repo/nested"
echo 'gitdir: /nonexistent' >"$tasks/broken/.git"
ln -s "$cache/yarn" "$tasks/link"
mkdir -p "$tasks/gomod/pkg@v1"
touch "$tasks/gomod/pkg@v1/file.go"
chmod a-w "$tasks/gomod/pkg@v1" "$tasks/gomod/pkg@v1/file.go"
find "$HOME" "$ROOT/tmp/go-build-old" -exec touch -h -d '30 days ago' {} +
echo x >"$tasks/live/fresh"
touch -d '30 days ago' "$tasks/live"
LSOF_OUTPUT=$(printf 'p1\nn%s\n' "$tasks/open/held")
export LSOF_OUTPUT
out=$(bash "$ROOT/cleanup.sh" --scratch-only -v)
[[ "$out" == *"$tasks/repo "*"Git checkout,"* ]]
[[ -d "$tasks/idle" && "$out" == *"[DRY]    $tasks/idle"* ]]
echo 'ok   scratch dry-run removes nothing'

bash "$ROOT/cleanup.sh" --scratch-only -y -f 0 >/dev/null
[[ ! -e "$tasks/gomod" ]]
echo 'ok   read-only module cache goes'
[[ ! -e "$tasks/idle" && -d "$tasks/live/inputs" && -d "$tasks/open" ]]
[[ -d "$tasks/repo/nested/.git" && -f "$tasks/broken/.git" && -L "$tasks/link" ]]
[[ -d "$ROOT/tmp/go-build-old" && -d "$cache/yarn" && -d "$HOME/e2e-tmp" ]]
echo 'ok   daily cleanup preserves active tasks, repositories, links, /tmp and unrelated caches'

mkdir "$tasks/old"
touch -d '10 days ago' "$tasks/old"
bash "$ROOT/cleanup.sh" -y -f 101 >/dev/null
[[ -d "$tasks/old" ]]
bash "$ROOT/cleanup.sh" -y -o 7 -f 101 >/dev/null
[[ ! -e "$tasks/old" && -d "$cache/yarn" && -d "$HOME/e2e-tmp" ]]
echo 'ok   -o limits overflow cleanup to task directories'

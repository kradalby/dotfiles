# GC roots for the sfiber systems its hosts substitute from tsnixcache. CI
# outputs are not roots, and any tsnixcache GC rule runs a full collection, so
# without these a release can vanish before production gets it.
#
# Layout: <root>/<commit>/<nixosConfiguration>. Kept: the newest green commits
# on main, the last releases production has run, and pinned commits.
#
# TODO(gradient): garnix's database lists the systems. Only list_systems knows
# that; replace it when garnix goes away.
{ config, pkgs, ... }:
let
  # Bounds what is kept. Commits share nearly everything until nixpkgs moves.
  keepCommits = 20;
  # What production runs, and the one before it to roll back to.
  keepReleases = 2;
  # Full hashes to keep besides those, such as a rollback target that production
  # ran before this unit existed. The unit fails while one is not in the store.
  pinCommits = [ ];

  sfiber-roots = pkgs.writeShellApplication {
    name = "sfiber-roots";
    runtimeInputs = [
      config.nix.package
      config.virtualisation.incus.clientPackage
      pkgs.coreutils
      pkgs.curl
      pkgs.findutils
      pkgs.gnugrep
      pkgs.gnused
      pkgs.jq
    ];
    # The environment overrides let checks/sfiber-roots drive the same script.
    text = ''
      root="''${SR_ROOT:-/nix/var/nix/gcroots/sfiber-releases}"
      releases="''${SR_RELEASES:-/var/lib/sfiber-roots/releases}"
      incus="''${SR_INCUS:-incus}"
      curl="''${SR_CURL:-curl}"
      nix_store="''${SR_NIX_STORE:-nix-store}"
      read -ra pins <<<"''${SR_PINS-${toString pinCommits}}"

      # Prints "commit system path" for the newest green commits, and for the
      # quoted, comma-separated commits in $1.
      list_systems() {
        # One good build of a system is enough: a pending or failed re-run must
        # not cost a commit its roots.
        "$incus" exec garnix -- /run/current-system/sw/bin/psql -U postgres garnix -XAt -F ' ' -c "
          with latest as (
            select distinct on (git_commit, package) git_commit, package, status,
              output_paths->>'out' as out,
              min(id) over (partition by git_commit) as first
            from builds
            where repo_user = 'kradalby' and repo_name = 'sfiber'
              and branch = 'main' and package_type = 'nixosConfiguration'
            order by git_commit, package,
              (status = 'success' and output_paths is not null) desc nulls last, id desc
          ), green as (
            select git_commit, min(first) as first from latest group by git_commit
            having bool_and(coalesce(status = 'success' and out is not null, false))
          )
          select git_commit, package, out from latest join green using (git_commit)
          where git_commit in (select git_commit from green order by first desc limit ${toString keepCommits})
            or git_commit in ($1)
          order by green.first desc, package" </dev/null
      }

      mkdir -p "$root" "$(dirname "$releases")"
      touch "$releases"

      # Production names its own release: no credentials for the private repo
      # needed. Unreachable means no news, so the known releases stay.
      current=$("$curl" -fsS -m 20 -H 'Accept: application/json' https://minside.sandefjordfiber.no/version |
        jq -r .commit) || current=
      if [[ "$current" =~ ^[0-9a-f]{40}$ ]]; then
        { grep -vx "$current" "$releases" || true; echo "$current"; } |
          tail -n ${toString keepReleases} >"$releases.tmp"
        mv "$releases.tmp" "$releases"
      else
        echo "production did not report its commit, keeping the known releases" >&2
      fi
      required=$({ cat "$releases"; printf '%s\n' "''${pins[@]}"; } | grep . | sort -u) || true

      # Stopping the VM for good must not page forever, and the roots are safe:
      # they stay as they are. Other alerts notice a VM that is down by accident.
      if [ "$("$incus" list '^garnix$' -f csv -c s)" = STOPPED ]; then
        echo "the garnix VM is stopped, leaving the roots alone" >&2
        exit 0
      fi

      quoted=$(sed "/./s/.*/'&'/" <<<"$required" | paste -sd, -)
      rows=$(list_systems "''${quoted:-null}")

      # Nothing below may run on an empty answer: it would drop every root.
      if [ -z "$rows" ]; then
        echo "garnix lists no green sfiber commits, leaving the roots alone" >&2
        exit 1
      fi

      incomplete=
      while read -r commit name path; do
        link="$root/$commit/$name"
        [ "$(readlink "$link" || true)" = "$path" ] && [ -e "$path" ] && continue
        mkdir -p "$root/$commit"
        # Never fetch or build here: a path that is gone is reported below.
        # Not ln: --realise also tells a collection that is already running.
        if ! "$nix_store" --check-validity "$path" 2>/dev/null ||
          ! "$nix_store" --option substitute false --realise "$path" --add-root "$link" >/dev/null; then
          rm -f "$link"
          echo "not in the store: $commit $name" >&2
          incomplete+=" $commit "
        fi
      done <<<"$rows"

      keep=$(cut -d' ' -f1 <<<"$rows" | cat - <(echo "$required") | sort -u)
      for dir in "$root"/*/; do
        [ -d "$dir" ] || continue
        commit=$(basename "$dir")
        grep -qx "$commit" <<<"$keep" || rm -r "$dir"
      done
      find "$root" -mindepth 1 -type d -empty -delete

      # Old commits on main may be gone. A release or a pin may not.
      failed=0
      while read -r commit; do
        [ -n "$commit" ] || continue
        if [ ! -d "$root/$commit" ] || [[ "$incomplete" == *" $commit "* ]]; then
          echo "release or pin $commit is not complete in the store: re-run its garnix build" >&2
          failed=1
        fi
      done <<<"$required"
      exit "$failed"
    '';
  };
in
{
  systemd.services.sfiber-roots = {
    description = "Keep sfiber releases from being garbage collected";
    after = [
      "incus.service"
      "network-online.target"
    ];
    wants = [ "network-online.target" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${sfiber-roots}/bin/sfiber-roots";
      StateDirectory = "sfiber-roots";
      TimeoutStartSec = "5min";
    };
  };
  systemd.timers.sfiber-roots = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "10min";
      OnCalendar = "*:0/10";
    };
  };
}

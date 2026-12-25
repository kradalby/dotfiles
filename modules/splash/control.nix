{
  pkgs,
  label,
  stateDir,
}:
pkgs.writeShellApplication {
  name = "splashctl";
  runtimeInputs = [ pkgs.flock ];
  text = ''
    domain="gui/$(id -u)"
    label=${pkgs.lib.escapeShellArg label}
    service="$domain/$label"
    state=${pkgs.lib.escapeShellArg stateDir}
    umask 077

    mkdir -p "$state"
    exec {lock}>>"$state/.control.lock"
    flock "$lock"

    loaded() {
      launchctl print "$service" >/dev/null 2>&1
    }

    unload() {
      local rc=0
      if ! loaded; then
        launchctl print "$domain" >/dev/null
        return
      fi
      launchctl bootout "$service" || rc=$?
      # launchd may still be tearing down the job when bootout returns.
      if ((rc != 0 && rc != 36)) && loaded; then return "$rc"; fi
      for ((i=0; i<60; i++)); do
        if ! loaded; then return 0; fi
        sleep 1
      done
      echo "Timed out unloading $label" >&2
      return 1
    }

    case "''${1:-}" in
      pause|stop)
        # A concurrent LaunchAgent reload must see a persistent stop before bootout.
        rollback=false
        if [[ "$1" == stop && ! -f "$state/stopped" ]]; then
          touch "$state/stopped"
          rollback=true
        fi
        if ! unload; then
          if "$rollback"; then rm -f "$state/stopped"; fi
          exit 1
        fi
        if [[ "$1" == pause && ! -f "$state/stopped" ]]; then
          touch "$state/paused"
        fi
        ;;
      start|resume)
        prior=()
        for marker in "$state/stopped" "$state/paused"; do
          if [[ -f "$marker" ]]; then prior+=("$marker"); fi
        done
        rm -f "$state/stopped" "$state/paused"
        if loaded; then
          launchctl kickstart "$service"
        else
          launchctl bootstrap "$domain" "$HOME/Library/LaunchAgents/$label.plist"
        fi || {
          if ((''${#prior[@]})); then touch "''${prior[@]}"; fi
          exit 1
        }
        ;;
      status)
        if [[ -f "$state/stopped" ]]; then
          echo stopped
        elif [[ -f "$state/paused" ]]; then
          echo paused
        elif info=$(launchctl print "$service" 2>/dev/null); then
          awk -F ' = ' '/state = / { print $2; exit }' <<<"$info"
        else
          launchctl print "$domain" >/dev/null
          echo unloaded
        fi
        ;;
      *)
        echo "Usage: splashctl {start|stop|pause|resume|status}" >&2
        exit 2
        ;;
    esac
  '';
}

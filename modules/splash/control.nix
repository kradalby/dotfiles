{
  pkgs,
  label,
  stateDir,
}:
pkgs.writeShellApplication {
  name = "splashctl";
  text = ''
    domain="gui/$(id -u)"
    label=${pkgs.lib.escapeShellArg label}
    service="$domain/$label"
    state=${pkgs.lib.escapeShellArg stateDir}
    umask 077

    case "''${1:-}" in
      pause|stop)
        mkdir -p "$state"
        if launchctl print "$service" >/dev/null 2>&1; then
          launchctl bootout "$service"
        fi
        if [[ "$1" == stop ]]; then
          touch "$state/stopped"
        elif [[ ! -f "$state/stopped" ]]; then
          touch "$state/paused"
        fi
        ;;
      start|resume)
        rm -f "$state/stopped" "$state/paused"
        if launchctl print "$service" >/dev/null 2>&1; then
          launchctl kickstart "$service"
        else
          launchctl bootstrap "$domain" "$HOME/Library/LaunchAgents/$label.plist"
        fi
        ;;
      status)
        if [[ -f "$state/stopped" ]]; then
          echo stopped
        elif [[ -f "$state/paused" ]]; then
          echo paused
        else
          launchctl print "$service" | awk -F ' = ' '/state = / { if (!seen++) print $2 }'
        fi
        ;;
      *)
        echo "Usage: splashctl {start|stop|pause|resume|status}" >&2
        exit 2
        ;;
    esac
  '';
}

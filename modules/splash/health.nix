{ pkgs }:
let
  model = import ../../common/models.nix;
in
pkgs.writeShellApplication {
  name = "splash-health";
  runtimeInputs = [ pkgs.jq ];
  text = ''
    value=0
    if reply=$(curl -fsS --max-time 10 https://${model.tailnetHost}/splash-health); then
      case "$reply" in
        idle) value=-1 ;;
        syncing) value=2 ;;
        *)
          if jq -e --arg id ${pkgs.lib.escapeShellArg model.id} 'any(.data[]; .id == $id)' <<<"$reply" >/dev/null; then
            value=1
          fi
          ;;
      esac
    fi
    printf 'splash_model_available %s\n' "$value" |
      curl -fsS --max-time 15 -X PUT --data-binary @- \
        http://pushgateway.dalby.ts.net/metrics/job/splash/instance/kratail2
  '';
}

{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.dev;
  dir = "/var/lib/setec-secrets";
  default = lib.head cfg.claudeAccounts;

  # Prints the account in use: the user's pick if it is still configured,
  # else the first one.
  current = ''
    account=$(cat "$HOME/.config/claude-account" 2>/dev/null || true)
    case " ${lib.concatStringsSep " " cfg.claudeAccounts} " in
      *" $account "*) ;;
      *) account=${default} ;;
    esac
  '';

  claudeAccount = pkgs.writeShellScriptBin "claude-account" ''
    # Show or pick the Claude subscription for new sessions on this host.
    ${current}
    if [ $# -eq 0 ]; then
      echo "in use: $account"
      echo "available: ${lib.concatStringsSep " " cfg.claudeAccounts}"
      exit 0
    fi
    [ -r "${dir}/claude-token-$1" ] || { echo "no token for '$1'" >&2; exit 1; }
    mkdir -p "$HOME/.config"
    echo "$1" >"$HOME/.config/claude-account"
    echo "new sessions use: $1"
  '';
in
{
  options.my.dev = {
    claudeLogin = lib.mkEnableOption ''
      an interactive Claude `/login` on this host instead of a yearly token.
      A token cannot do Remote Control or claude.ai connectors, and wins over
      a login when set
    '';

    claudeAccounts = lib.mkOption {
      type = lib.types.nonEmptyListOf lib.types.str;
      default = [ "kradalby" ];
      description = ''
        Claude subscriptions whose yearly token (setec
        `claude/<account>/oauth-token`) this host fetches. The first is used
        until `claude-account <name>` picks another.
      '';
    };
  };

  config = lib.mkIf (!cfg.claudeLogin) {
    services.setec-secrets = lib.listToAttrs (
      map (
        account:
        lib.nameValuePair "claude-token-${account}" {
          secret = "claude/${account}/oauth-token";
          owner = "kradalby";
        }
      ) cfg.claudeAccounts
    );

    home-manager.users.kradalby = {
      home.packages = [ claudeAccount ];
      home.sessionVariablesExtra = ''
        ${current}
        if [ -r "${dir}/claude-token-$account" ]; then
          export CLAUDE_CODE_OAUTH_TOKEN="$(cat "${dir}/claude-token-$account")"
        fi
        unset account
      '';
    };
  };
}

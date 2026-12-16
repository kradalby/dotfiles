{
  config,
  pkgs,
  lib,
  ...
}:
let
  setec = config.services.setec-secrets;
  secret = field: {
    secret = "atuin/kradalby/${field}";
    owner = "kradalby";
  };
in
{
  services.setec-secrets = {
    atuin-username = secret "username";
    atuin-password = secret "password";
    atuin-key = secret "key";
  };

  home-manager.users.kradalby = {
    imports = [ ../../home/atuin.nix ];
    my.atuin.enable = true; # personal account (shared with krair)

    # The secrets land a few minutes after first boot, hence the retry.
    systemd.user.services.atuin-login = {
      Unit.Description = "Log atuin in with the shared account";
      Service = {
        Type = "oneshot";
        Restart = "on-failure";
        RestartSec = 60;
        ExecStart = pkgs.writeShellScript "atuin-login" ''
          atuin=${lib.getExe pkgs.atuin}
          "$atuin" status 2>/dev/null | grep -q '^Username:' && exit 0
          # All three or nothing: `login -k ""` reuses a local key, and that
          # key cannot decrypt the shared history.
          for f in ${setec.atuin-username.path} ${setec.atuin-password.path} ${setec.atuin-key.path}; do
            [ -s "$f" ] || exit 1
          done
          # shortcut: password and key are on argv, atuin has no file input; fine on a single-user box, change if other users get shells here.
          exec "$atuin" login \
            -u "$(cat ${setec.atuin-username.path})" \
            -p "$(cat ${setec.atuin-password.path})" \
            -k "$(cat ${setec.atuin-key.path})"
        '';
      };
      Install.WantedBy = [ "default.target" ];
    };
  };
}

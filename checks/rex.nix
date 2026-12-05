{ pkgs, self }:
let
  inherit (pkgs) lib;
  hosts = lib.filterAttrs (name: _: !(lib.hasInfix "." name)) self.nixosConfigurations;
  valid =
    host:
    let
      cfg = host.config.services.rex;
      login = cfg.loginServer;
    in
    if login.enable then
      !cfg.enable
      && !login.allowAnonymous
      && login.pam
      && login.extraListen == [ ]
      &&
        login.accounts == {
          kradalby.principals = [
            "tailscale:kradalby@kradalby.no"
            "peer:${toString host.config.users.users.kradalby.uid}"
          ];
        }
      && login.tailscaleServe.enable
      && host.config.environment.etc."rex/ac-server".text == "unix:///run/rex/login-server.sock\n"
    else
      host.config.home-manager.users.kradalby.services.rex.enable
      && host.config.users.users.kradalby.linger;
  personal = self.nixosConfigurations.proton-ldn.extendModules {
    modules = [ ../profiles/rex-personal.nix ];
  };
  failed = lib.attrNames (lib.filterAttrs (_: host: !(valid host)) hosts);
in
assert self.homeConfigurations."ubuntu@kradalby-llm".config.services.rex.enable;
assert lib.all (host: host.config.services.rex.loginServer.enable) (lib.attrValues hosts);
assert !personal.config.services.rex.loginServer.enable;
assert valid personal;
assert !personal.config.home-manager.users.kradalby.services.rex.tailscale.enable;
assert lib.assertMsg (
  failed == [ ]
) "Unexpected Rex access on: ${lib.concatStringsSep ", " failed}";
pkgs.runCommand "rex-access" { } ''
  source ${../pkgs/scripts/rex-rollout.sh}
  pin=1.0.2-snapshot.3031
  test "$(version_from_path "/nix/store/hash-rex-$pin/bin/rex")" = "$pin"
  test "$(version_from_path /usr/bin/rex)" = unverified
  check_report host "$pin" "$(printf 'cli\t%s\nrex-login-server.service\t%s\n' "$pin" "$pin")"
  if check_report host "$pin" "$(printf 'cli\t%s\naccount-pid-100\t0.1.0-snapshot.2756\n' "$pin")"; then
    echo 'a stale account server passed rollout verification' >&2
    exit 1
  fi
  touch "$out"
''

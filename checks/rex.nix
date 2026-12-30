{ pkgs, self }:
let
  inherit (pkgs) lib;
  hosts = lib.filterAttrs (name: _: !(lib.hasInfix "." name)) self.nixosConfigurations;
  # Untrusted hosts: no Rex of either kind.
  noRex = [
    "hermes"
    "mail-giga"
    "mcp-giga"
  ];
  valid =
    name: host:
    let
      cfg = host.config.services.rex;
      login = cfg.loginServer;
    in
    if lib.elem name noRex then
      !cfg.enable && !login.enable && !(host.config ? home-manager.users.kradalby)
    else if login.enable then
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
      && host.config.environment.etc."rex/ac-server".text == "unix:///run/rex/login-server.sock\n"
      && login.tailscaleServe.enable
    else
      host.config.home-manager.users.kradalby.services.rex.enable
      && host.config.users.users.kradalby.linger;
  personal = self.nixosConfigurations.proton-ldn.extendModules {
    modules = [ ../profiles/rex-personal.nix ];
  };
  failed = lib.attrNames (lib.filterAttrs (name: host: !(valid name host)) hosts);
in
assert !personal.config.services.rex.loginServer.enable;
assert valid "proton-ldn" personal;
assert !personal.config.home-manager.users.kradalby.services.rex.tailscale.enable;
assert lib.assertMsg (
  failed == [ ]
) "Unexpected Rex access on: ${lib.concatStringsSep ", " failed}";
pkgs.runCommand "rex-access" { } "touch $out"

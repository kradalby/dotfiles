{ inputs, ... }:
{
  # Lends the security key of this Mac to the machines below. The menu bar
  # app asks before each use.
  home-manager.users.kradalby = {
    imports = [ inputs.tsfido.homeManagerModules.default ];

    services.tsfido = {
      enable = true;
      hosts = [ "hermes" ];
    };
  };
}

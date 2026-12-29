{ inputs, pkgs, ... }:
{
  # Lends the security key of this Mac to the machines below. The menu bar
  # app asks before each use.
  home-manager.users.kradalby = {
    imports = [ inputs.tsfido.homeManagerModules.default ];

    services.tsfido = {
      enable = true;
      # The module builds with our nixpkgs by default; its Rust is too old
      # for the app.
      package = inputs.tsfido.packages.${pkgs.stdenv.hostPlatform.system}.tsfido;
      hosts = [ "hermes" ];
    };
  };
}

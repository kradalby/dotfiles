# gh-<name>: gh with its own narrower token from setec.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # Command suffix to setec secret.
  tokens = {
    # For pull requests at juanfont/headscale: a fine-grained token cannot open
    # one in another owner's repo. Classic, so it also writes to every other
    # public repo of kradalby.
    hs-all = "github/hs-all/token";
    # Read and write: juanfont/headscale only.
    hs-up = "github/hs-up/token";
  };

  gh = lib.getExe config.home-manager.users.kradalby.programs.gh.package;

  # Fails without its token: falling back would use the broad one.
  wrapper =
    name: _:
    pkgs.writeShellScriptBin "gh-${name}" ''
      GH_TOKEN=$(cat ${config.services.setec-secrets."github-token-${name}".path}) || exit 1
      export GH_TOKEN
      exec ${gh} "$@"
    '';
in
{
  services.setec-secrets = lib.mapAttrs' (
    name: secret:
    lib.nameValuePair "github-token-${name}" {
      inherit secret;
      owner = "kradalby";
    }
  ) tokens;

  home-manager.users.kradalby.home.packages = lib.mapAttrsToList wrapper tokens;
}

# ragenix with the SSH keys in 1Password, so no private key has to be on disk.
# The identity is the plugin's default one: it holds no secret, and tries every
# SSH key in 1Password.
{ pkgs }:
let
  identity = pkgs.writeText "age-1password-identity" "AGE-PLUGIN-1P-1X2NELQ\n";
in
pkgs.writeShellScriptBin "ragenix" ''
  export PATH=${pkgs.unstable.age-plugin-1p}/bin:$PATH
  exec ${pkgs.unstable.ragenix}/bin/ragenix --identity ${identity} "$@"
''

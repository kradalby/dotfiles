# ragenix with the SSH keys in 1Password, so no private key has to be on disk.
# An identity only names the 1Password item; it is not secret. Make one with
# `age-plugin-1p -g "op://Private/<item>/private key"`.
{ pkgs }:
let
  identities = pkgs.writeText "age-1password-identities" ''
    # op://Private/id_ed25519 - kradalby
    AGE-PLUGIN-1P-1X2NELQ
    # op://Private/id_ed25519 - kratail2
    AGE-PLUGIN-1P-1X2NELQ
  '';
in
pkgs.writeShellScriptBin "ragenix" ''
  export PATH=${pkgs.unstable.age-plugin-1p}/bin:$PATH
  exec ${pkgs.unstable.ragenix}/bin/ragenix --identity ${identities} "$@"
''

# No SSH key for GitHub on the herd: kradalby and juanfont repos go over HTTPS
# with tokens from setec, and commits are signed with a shared key from setec.
# Other owners keep SSH and need a key on the host.
{
  config,
  pkgs,
  lib,
  ...
}:
let
  secrets = config.services.setec-secrets;
  token = secrets.github-token.path;

  # Reads the file on every call, so git works in units with no login
  # environment and a rotated token needs no restart. Silent when the file is
  # missing, so the next helper (gh) answers.
  gitCredential =
    file:
    pkgs.writeShellScript "git-credential-setec" ''
      [ "$1" = get ] && [ -r ${file} ] || exit 0
      echo username=x-access-token
      echo "password=$(cat ${file})"
    '';

  githubHttps =
    owner:
    lib.nameValuePair "https://github.com/${owner}/" rec {
      insteadOf = [
        "git@github.com:${owner}/"
        "ssh://git@github.com/${owner}/"
        # git does not rewrite twice, so home/git.nix's gh: alias needs its own entry.
        "gh:${owner}/"
      ];
      pushInsteadOf = insteadOf;
    };
in
{
  options.my.dev.ownSigningKey = lib.mkEnableOption "signing with the host's own ~/.ssh/id_ed25519 instead of the shared herd key";

  config = {
    # Fine-grained, one per box: the host names the secret. Listed repos only,
    # and no push that touches a workflow file.
    services.setec-secrets.github-token.owner = "kradalby";

    # One key shared by the herd. Registered at GitHub by hand (`gh api
    # user/ssh_signing_keys`): the terraform provider has no resource for it.
    services.setec-secrets.git-signing-key = lib.mkIf (!config.my.dev.ownSigningKey) {
      secret = "git/kradalby/dev-signing-key";
      owner = "kradalby";
    };

    home-manager.users.kradalby = {
      programs.git.settings = {
        user.signingkey = lib.mkIf (
          !config.my.dev.ownSigningKey
        ) config.services.setec-secrets.git-signing-key.path;
        url = lib.listToAttrs (
          map githubHttps [
            "kradalby"
            "juanfont"
          ]
        );
        # Owner paths only: any other GitHub URL keeps the host's own gh login.
        # Git reads these after the plain github.com entry, so the reset holds.
        credential =
          lib.mapAttrs
            (_: file: {
              helper = [
                "" # drop inherited helpers
                "${gitCredential file}"
                "${lib.getExe pkgs.gh} auth git-credential"
              ];
            })
            {
              "https://github.com/kradalby" = token;
              # A fine-grained token of one owner cannot reach another.
              "https://github.com/juanfont" = secrets.github-token-hs-up.path or token;
            };

        commit.gpgsign = true;
        gpg.format = "ssh";
        "gpg \"ssh\"".allowedSignersFile = "~/.ssh/allowed_signers";
      };

      # Token for the gh command only, read per call. A shell-wide GH_TOKEN would
      # also reach gh's git helper for every other owner. programs.gh calls its
      # own store path for that helper, so this wrapper does not.
      home.packages = [
        (lib.hiPrio (
          pkgs.writeShellScriptBin "gh" ''
            if [ -z "''${GH_TOKEN-}" ] && [ ! -e "$HOME/.config/gh/hosts.yml" ] && [ -r ${token} ]; then
              GH_TOKEN=$(cat ${token})
              export GH_TOKEN
            fi
            exec ${lib.getExe config.home-manager.users.kradalby.programs.gh.package} "$@"
          ''
        ))
      ];
    };
  };
}

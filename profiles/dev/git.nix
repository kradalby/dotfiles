# No SSH key for GitHub on the herd: kradalby and juanfont repos go over HTTPS
# with a token from setec, and commits are signed with a shared key from setec.
# Other owners keep SSH and need a key on the host.
{
  config,
  pkgs,
  lib,
  ...
}:
let
  token = config.services.setec-secrets.github-token.path;

  # Reads the file on every call, so git works in units with no login
  # environment and a rotated token needs no restart. Silent when the file is
  # missing, so the next helper (gh) answers.
  gitCredential = pkgs.writeShellScript "git-credential-setec" ''
    [ "$1" = get ] && [ -r ${token} ] || exit 0
    echo username=x-access-token
    echo "password=$(cat ${token})"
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
    # Classic token, scopes `repo` and `workflow`: a fine-grained one cannot
    # reach juanfont, and pushes that touch workflow files need the second.
    services.setec-secrets.github-token = {
      secret = "github/kradalby/dev-token";
      owner = "kradalby";
    };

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
          lib.genAttrs
            [
              "https://github.com/kradalby"
              "https://github.com/juanfont"
            ]
            (_: {
              helper = [
                "" # drop inherited helpers
                "${gitCredential}"
                "${lib.getExe pkgs.gh} auth git-credential"
              ];
            });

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

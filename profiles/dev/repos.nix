# The checkouts every dev box starts with: the ones in regular use, clone the
# rest by hand. Only clones what is missing: an existing ~/git/<name> is never
# touched.
{
  config,
  pkgs,
  lib,
  ...
}:
let
  github = path: "https://github.com/${path}";
  own = name: { origin = github "kradalby/${name}"; };
  # Our copy, with the project it comes from as a second remote.
  copyOf =
    name: path:
    own name
    // {
      upstream = github path;
    };

  repos =
    lib.genAttrs [
      "SwiftExif"
      "TubeLogger2000"
      "asparges"
      "dotfiles"
      "garnixlogs"
      "ghdl"
      "gigahost-go"
      "golinkdiff"
      "gososi"
      "headscale-bench"
      "homewizard-p1-exporter"
      "hugin"
      "hvor"
      "infrastructure"
      "kra"
      "libdns-gigahost"
      "map.kradalby.no"
      "mcp-gate"
      "munin"
      "nefit-go"
      "nefit-homekit"
      "qlimaster"
      "resume"
      "sfiber"
      "tasmota-exporter"
      "tasmota-go"
      "tasmota-homekit"
      "terraform-provider-gigahost"
      "ts1p"
      "tscap"
      "tsfido"
      "tsjit"
      "tsnixcache"
      "tsrestic"
      "wc3ts"
      "z2m-homekit"
    ] own
    // {
      flake-checks = own "kranix";
      quizmaster-page = own "leidenquiz";
      garnix = copyOf "garnix" "garnix-io/garnix-ci";
      headscale = copyOf "headscale" "juanfont/headscale";
      nixpkgs = {
        origin = github "NixOS/nixpkgs";
        fork = github "kradalby/nixpkgs";
      };
      tailscale.origin = github "tailscale/tailscale";
    };

  cloneAll = pkgs.writeShellApplication {
    name = "clone-repos";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.direnv
      pkgs.git
    ];
    text = ''
      # The token lands a few minutes after first boot; without it the private
      # repos fail one by one.
      [ -r ${config.services.setec-secrets.github-token.path} ]
      export GIT_TERMINAL_PROMPT=0
      mkdir -p "$HOME/git"
      cd "$HOME/git"
      rc=0

      # clone NAME ORIGIN [REMOTE URL]...
      # Callers use ||, which turns errexit off in here: check every step.
      clone() {
        local name=$1 origin=$2 tmp opts=()
        shift 2
        [ ! -e "$name" ] || return 0
        while [ $# -gt 0 ]; do
          opts+=(-c "remote.$1.url=$2" -c "remote.$1.fetch=+refs/heads/*:refs/remotes/$1/*")
          shift 2
        done
        # Renamed when complete, so a killed clone is never taken for a checkout.
        # git deletes the directory itself when it fails or is stopped. The limit
        # keeps one hung connection from starving the rest.
        tmp=$(mktemp -u ".clone-$name.XXXXXX")
        timeout 1h git clone --quiet "''${opts[@]}" "$origin" "$tmp" || return 1
        mv -T "$tmp" "$name" || return 1
        # Own repos only: allow runs whatever .envrc the repo ships.
        if [[ "$origin" == ${github "kradalby/"}* && -f "$name/.envrc" ]]; then
          direnv allow "$name"
        fi
      }

      ${lib.concatStringsSep "\n" (
        lib.mapAttrsToList (
          name: remotes:
          "clone ${
            lib.escapeShellArgs (
              [
                name
                remotes.origin
              ]
              ++ lib.concatLists (
                lib.mapAttrsToList (n: u: [
                  n
                  u
                ]) (removeAttrs remotes [ "origin" ])
              )
            )
          } || rc=1"
        ) repos
      )}
      exit "$rc"
    '';
  };
in
{
  home-manager.users.kradalby.systemd.user.services.clone-repos = {
    Unit.Description = "Clone the usual repositories into ~/git";
    Service = {
      # Not oneshot: activation would wait for every clone and time out.
      Type = "exec";
      Restart = "on-failure";
      RestartSec = 60;
      ExecStart = lib.getExe cloneAll;
    };
    Install.WantedBy = [ "default.target" ];
  };
}

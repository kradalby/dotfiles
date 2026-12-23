# The checkouts every dev box starts with. Only clones what is missing: an
# existing ~/git/<name> is never touched.
{
  config,
  pkgs,
  lib,
  ...
}:
let
  github = path: "https://github.com/${path}";
  own = name: { origin = github "kradalby/${name}"; };
  # Someone else's repo, with our fork as a second remote.
  forked = path: {
    origin = github path;
    fork = github "kradalby/${baseNameOf path}";
  };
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
      "aspargesgaarden-elm"
      "betteroako"
      "cloud-native-days-norway-2026"
      "dotfiles"
      "fiken-go"
      "garnixlogs"
      "ghdl"
      "gigahost-go"
      "golinkdiff"
      "gonix"
      "gopkcs11"
      "gososi"
      "headscale-bench"
      "homewizard-p1-exporter"
      "hugin"
      "hvor"
      "infrastructure"
      "kra"
      "libdns-gigahost"
      "map.kradalby.no"
      "munin"
      "nefit-go"
      "nefit-homekit"
      "neovim"
      "qlimaster"
      "resume"
      "sfiber"
      "ssh-agent-mux"
      "tasmota-exporter"
      "tasmota-go"
      "tasmota-homekit"
      "terraform-provider-gigahost"
      "ts1p"
      "tscap"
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
      incus = copyOf "incus" "lxc/incus";
      incus-os = copyOf "incus-os" "lxc/incus-os";
      koanf.origin = github "knadh/koanf";
      netbird.origin = github "netbirdio/netbird";
      tailscale.origin = github "tailscale/tailscale";
    }
    // lib.listToAttrs (
      map (path: lib.nameValuePair (baseNameOf path) (forked path)) [
        "AndrewBoessen/dust"
        "NixOS/nixpkgs"
        "RoversX/ThinkTerm"
        "ananthb/xmorph"
        "anthropics/oss-scanner"
        "boinkor-net/hoopsnake"
        "boinkor-net/tsnsrv"
        "scottjab/folio"
        "shayne/tsnet-serve"
        "tailscale-dev/tclip"
        "tailscale/golink"
        "tailscale/tsidp"
      ]
    );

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

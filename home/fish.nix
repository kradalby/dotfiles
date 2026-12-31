{
  pkgs,
  lib,
  config,
  ...
}:
{
  imports = [ ../common/var.nix ];

  programs.fish = {
    enable = true;
    plugins = [
      # Need this when using Fish as a default macOS shell in order to pick
      # up ~/.nix-profile/bin
      {
        name = "nix-env";
        src = pkgs.fish-plugin-srcs.nix-env;
      }
      {
        name = "abbr-tips";
        src = pkgs.fish-plugin-srcs.abbr-tips;
      }
    ];

    # A block's programs inherit this, so the kernel kills them before the Rex
    # server, which cannot go below the user manager's score. Nix builders still
    # go first.
    shellInit = ''
      if set -q REX_BLOCK; and test -w /proc/self/oom_score_adj
        echo 300 >/proc/self/oom_score_adj
      end
    '';

    loginShellInit =
      let
        fishReorderPath = path: "fish_add_path --move --prepend ${path}";

        path = [
          (fishReorderPath "/opt/homebrew/sbin")
          (fishReorderPath "/nix/var/nix/profiles/default/bin")
          (fishReorderPath "/etc/profiles/per-user/$USER/bin")
          (fishReorderPath "/run/current-system/sw/bin")
        ]
        ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [
          # Where sudo lives, needed for linux.
          (fishReorderPath "/run/wrappers/bin")
        ];
      in
      ''
        ${builtins.concatStringsSep "\n" path}
      '';

    interactiveShellInit = lib.mkMerge [
      ''
        source ${../pkgs/scripts/llmpush.fish}
      ''
      # Shell startup resets PATH, which puts the installed rex ahead of the one
      # matching this session's server. A running server keeps its version across
      # upgrades.
      (lib.mkAfter ''
        if set -q REX_BIN_DIR
          fish_add_path --path --prepend --move $REX_BIN_DIR
        end
      '')
    ];

    shellAliases = {
      s = "${pkgs.findutils}/bin/xargs ${pkgs.perl}/bin/perl -pi -E";
      ag = "${pkgs.ripgrep}/bin/rg";
      cat = "${pkgs.bat}/bin/bat";
      du = "du -hs";
      ipython = "ipython --no-banner";
      ls = "${pkgs.eza}/bin/eza";
      mkdir = "mkdir -p";
      nvim = "nvim -p";
      ping = "${pkgs.prettyping}/bin/prettyping";
      vim = "nvim -p";
      watch = "${pkgs.viddy}/bin/viddy --shell ${pkgs.fish}/bin/fish --differences";

      osxphotos_missing_path = builtins.concatStringsSep " | " [
        "osxphotos query --json --only-photos"
        ''${pkgs.jq}/bin/jq ".[] | select((.path == null)and .path_edited == null)"''
      ];
      tailscale =
        if pkgs.stdenv.hostPlatform.isDarwin then
          "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
        else
          "tailscale";
      rex =
        if pkgs.stdenv.hostPlatform.isDarwin then
          "'/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex'"
        else
          "rex";
      ts = "tailscale";
      tss = "tailscale status";
      tsp = "tailscale ping";
    };

    # Abbreviate commonly used functions
    # An abbreviation will expand after <space> or <Enter> is hit
    shellAbbrs = config.my.shellAliases;

    # TODO: Figure out what this is renamed to
    functions = {
      mkcd = "mkdir -p $argv[1]; and cd $argv[1]";

      gi = "${pkgs.curl}/bin/curl -L -s https://www.gitignore.io/api/$argv";

      push = "${pkgs.git}/bin/git push origin -u (${pkgs.git}/bin/git rev-parse --abbrev-ref HEAD)";
      yolo = "${pkgs.git}/bin/git push -f origin (${pkgs.git}/bin/git rev-parse --abbrev-ref HEAD)";

      # Stores <host>'s post-quantum age recipient (secrets/README.md).
      age-update-key = ''
        set host $argv[1]
        set hostDash (echo $host | ${pkgs.gnused}/bin/sed 's/\./-/g')
        # Some hosts refuse root over SSH; the public half is world-readable.
        set pub (ssh root@$hostDash cat /etc/age/host-pq.pub; or ssh $hostDash cat /etc/age/host-pq.pub)
        or return
        # agenix silently skips an empty recipient, which would lock the host out.
        if not string match -q 'age1pq1*' -- "$pub"
          echo "$hostDash: no post-quantum recipient" >&2
          return 1
        end
        set out (${pkgs.git}/bin/git rev-parse --show-toplevel)/secrets/pq/$hostDash.pub; or return
        echo $pub >$out
        and echo "$out: "(string sub -l 20 -- $pub)…
      '';

      # Re-encrypts every secret, or only the names given, to the recipients in
      # secrets.nix. The identity and the cleartext stay in RAM where there is a
      # tmpfs (not on macOS).
      age-rekey = ''
        set root (${pkgs.git}/bin/git rev-parse --show-toplevel); or return
        test -d /dev/shm; and set -lx TMPDIR /dev/shm
        set -lx TMPDIR (mktemp -d); or return
        set -lx AGENIX_RULES $root/secrets/secrets.nix
        op document get age-pq-kradalby --out-file $TMPDIR/id >/dev/null
        set ids -i $TMPDIR/id
        test -f ~/.ssh/id_ed25519; and set -a ids -i ~/.ssh/id_ed25519
        set ret 0
        if test (count $argv) -eq 0
          ${pkgs.agenix}/bin/agenix -r $ids; or set ret 1
        else
          for f in $argv
            EDITOR=: ${pkgs.agenix}/bin/agenix -e $f $ids; or set ret 1
          end
        end
        rm -rf $TMPDIR
        return $ret
      '';

      depspush = ''
        if test -d .tack
          GITHUB_TOKEN=(${pkgs.gh}/bin/gh auth token) tack update; or return
          git add .tack
          git commit -m "tack: update"
        else
          nix flake update
          git add flake.lock
          git commit -m "nix: flake update"
        end
        git push
      '';

      docker-reset = ''
        docker system prune -af
        colima stop
        colima start --vm-type vz --cpu 6 --memory 12 --disk 100
      '';

      tsdev = ''
        set num $argv[1]
        set rest $argv[2..-1]
        set dir /tmp/"ts$num"
        mkdir -p $dir
        go run ./cmd/tailscale --socket=$dir/ts.sock $rest
      '';

      tsddev = ''
        set num $argv[1]
        set rest $argv[2..-1]
        set dir /tmp/"ts$num"
        mkdir -p $dir
        go run ./cmd/tailscaled --socket=$dir/ts.sock --statedir=$dir --state=$dir/ts.state --tun=userspace-networking --verbose 10 $rest
      '';

      z = ''
        if command -v zed-preview > /dev/null
            zed-preview $argv
        else if command -v zed > /dev/null
            zed $argv
        else
            echo "Zed editor is not installed. Please install zed or zed-preview."
        end
      '';

      ssh-rebind = ''
        # Find all SSH agent sockets from forwarded sessions
        set -l agent_sockets (${pkgs.findutils}/bin/find /tmp/ssh-* -type s -name "agent.*" 2>/dev/null)

        if test (count $agent_sockets) -eq 0
            echo "Error: No forwarded SSH agent found" >&2
            return 1
        end

        # Get the most recently modified socket
        set -l newest_socket (${pkgs.coreutils}/bin/ls -t $agent_sockets | head -n 1)

        # Test if the socket is functional
        if test -S "$newest_socket"
            set -gx SSH_AUTH_SOCK $newest_socket
        else
            echo "Error: Found socket but it's not valid: $newest_socket" >&2
            return 1
        end
      '';

    }
    // lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
      tmux-recreate-socket = ''
        # Recreate tmux socket by sending SIGUSR1 to the server
        # https://github.com/tmux/tmux/wiki/FAQ#tmux-says-no-sessions-when-i-try-to-attach-but-i-definitely-had-sessions
        set -l server_pid (${pkgs.procps}/bin/pgrep -x "tmux: server")

        if test -z "$server_pid"
            echo "No tmux server found"
            return 1
        end

        kill -USR1 $server_pid
        echo "Sent SIGUSR1 to tmux server (PID: $server_pid) to recreate socket"

        # Find the actual socket path from the server process
        set -l server_socket (${pkgs.gawk}/bin/awk '$NF ~ /tmux/ {print $NF}' /proc/$server_pid/net/unix)

        if test -z "$server_socket"
            echo "Warning: could not determine server socket path"
            return 0
        end

        # Determine where the client expects the socket
        set -l uid (id -u)
        set -l client_dir "/tmp"
        if set -q TMUX_TMPDIR
            set client_dir "$TMUX_TMPDIR"
        end
        set -l client_socket "$client_dir/tmux-$uid/default"

        if test "$server_socket" != "$client_socket"
            echo "Server socket: $server_socket"
            echo "Client expects: $client_socket"
            mkdir -p (dirname $client_socket)
            rm -f $client_socket
            ln -s $server_socket $client_socket
            echo "Created symlink: $client_socket -> $server_socket"
        end
      '';
    };
  };
}

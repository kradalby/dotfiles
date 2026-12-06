{
  config,
  pkgs,
  lib,
  ...
}:
let
  ai = import ./ai.nix { inherit lib; };
  agentsBase = builtins.readFile ../rc/AGENTS.md;
  agentsExtra = config.my.agents.extraInstructions;
  agentsContent = agentsBase + lib.optionalString (agentsExtra != "") ("\n" + agentsExtra);

  # Hook script that makes Claude Code's non-interactive Bash tool adopt
  # per-directory dev envs (direnv primary, `nix print-dev-env` fallback).
  # Wired into settings.json hooks via home/ai.nix.
  nixDevEnvHook = import ../pkgs/scripts/nix-dev-env.nix { inherit pkgs; };

  # Codex captures the environment at SessionStart; Bash loads the snapshot.
  codexDevEnvHook = import ../pkgs/scripts/codex-nix-dev-env-hook.nix { inherit pkgs; };
  codexEnvMigrate = import ../pkgs/scripts/codex-session-env-migrate.nix { inherit pkgs; };
in
{
  # Available options
  # https://nix-community.github.io/home-manager/options.html

  options.my.agents.extraInstructions = lib.mkOption {
    type = lib.types.lines;
    default = "";
    description = "Per-host markdown appended to the shared AGENTS.md/CLAUDE.md.";
  };

  imports = [
    ./git.nix
    ./fish.nix
    ./starship.nix
    ./ssh.nix
    ./ai-commands.nix
    ./ai-plugin-install.nix
    ./cooklang.nix

    ../modules/claude-code

    ./mutable-json.nix
    ./mcp.nix

    ../pkgs/home-packages.nix
  ];

  # settings.json/opencode.json are written by their clients at runtime, so
  # they cannot be read-only store symlinks. Deploy mutable copies + diff
  # helpers (claude-settings-diff/reset, opencode-diff/reset) instead.
  config.my.mutableJson = {
    claude-settings = {
      target = ".claude/settings.json";
      value = ai.claude;
    };
    opencode = {
      target = ".config/opencode/opencode.json";
      value = ai.opencode;
    };
  }
  // lib.optionalAttrs config.my.packages.ai.codex {
    # Both mutable: codex records hook trust and project trust into
    # config.toml, and other tools merge their hooks into hooks.json.
    codex = {
      target = ".codex/config.toml";
      format = "toml";
      value = ai.codex;
    };
    codex-hooks = {
      target = ".codex/hooks.json";
      value = ai.codexHooks;
    };
  }
  # The ChatGPT desktop app (every darwin host) reads ~/.codex too.
  // lib.optionalAttrs (config.my.packages.ai.codex || pkgs.stdenv.hostPlatform.isDarwin) {
    codex-keybindings = {
      target = ".codex/keybindings.json";
      value = [
        {
          command = "openAvatarOverlay";
          key = null;
        }
      ];
    };
  };

  # Claude settings are only seeded once. Let the pinned Rex installer merge
  # its resume hook into the live file as the upstream hook changes.
  config.home.activation.rexClaudeHook = lib.mkIf config.programs.claude-code.enable (
    lib.hm.dag.entryAfter [ "writeBoundary" "mutableJson" ] ''
      run env CLAUDE_CONFIG_DIR="$HOME/.claude" ${pkgs.rex-cli}/bin/rex --autostart=false skill setup --agent claude
    ''
  );

  # These files are seeded once, so migrate just our hook and environment
  # setting. Preserve other tools' entries, user hooks, project trust, and providers.
  config.home.activation.codexSessionEnvironment = lib.mkIf (config.my.mutableJson ? codex) (
    lib.hm.dag.entryAfter [ "writeBoundary" "mutableJson" ] ''
      run ${codexEnvMigrate}/bin/codex-session-env-migrate "$HOME/.codex" ${
        config.home.file.".codex/hooks.json.nix".source
      }
    ''
  );

  config.programs.claude-code = lib.mkIf config.my.packages.ai.enable {
    enable = true;
    # Keep Claude's original launch path through Home Manager's plugin wrapper
    # so Rex can identify the process when the resume hook reports it.
    package =
      let
        claude = pkgs.master.claude-code;
      in
      pkgs.symlinkJoin {
        name = "claude-code-launcher";
        paths = [ claude ];
        nativeBuildInputs = [ pkgs.makeWrapper ];
        postBuild = ''
          rm "$out/bin/claude"
          makeWrapper ${lib.getExe claude} "$out/bin/claude" --run ${lib.escapeShellArg ''
            # Rex replays the plugin flags that Home Manager prepends.
            plugins=()
            while [[ ''${1-} == --plugin-dir && $# -ge 2 ]]; do
              plugins+=("$1" "$2")
              shift 2
            done
            plugin_args=''${#plugins[@]}
            if [[ ''${1-} == --resume ]] && (( plugin_args && $# >= plugin_args + 2 )) &&
               [[ "$(printf '%q ' "''${@:3:plugin_args}")" == "$(printf '%q ' "''${plugins[@]}")" ]]; then
              set -- "$1" "$2" "''${@:plugin_args + 3}"
            fi
            set -- "''${plugins[@]}" "$@"
          ''}
        '';
        inherit (claude) meta;
      };
    plugins = pkgs.claude-plugins;
  };

  # XDG-compliant configs. Anything the program insists on reading from $HOME
  # directly stays in home.file below.
  config.xdg.configFile = {
    "ghostty/config".source = ../rc/ghostty;

    "opencode/AGENTS.md".text = agentsContent;
    # opencode equivalent of the Claude dev-env hook: a shell.env plugin that
    # injects the per-directory Nix dev env into every shell command. Auto-
    # discovered from the plugin dir; no opencode.json entry needed.
    "opencode/plugin/nix-dev-env.js".source = ../pkgs/scripts/opencode-nix-dev-env.js;

    "nix/nix.conf".text = ''
      experimental-features = nix-command flakes
    '';

    # rnb (remote nix builder) reads its registry from here; single
    # source of truth is common/rnb-builders.nix.
    "rnb/builders.json".text = builtins.toJSON (import ../common/rnb-builders.nix);
  };

  config.home = {
    stateVersion = "22.05";

    sessionPath = [
      # I dont think this should be needed, but it seems
      # to disappair...
      "/run/current-system/sw/bin"

      # This is a workaround as the path is not
      # available to mosh unless its loaded here.
      "/usr/local/bin"

      # On M Macs, homebrew is moved
      (lib.mkIf (
        pkgs.stdenv.hostPlatform.isDarwin && pkgs.stdenv.hostPlatform.isAarch64
      ) "/opt/homebrew/bin")

      # "/etc/profiles/per-user/$USER/bin"
      "$HOME/bin"
      "$HOME/.bin"
      "$HOME/.cargo/bin"
      "$HOME/.local/bin"
      "$HOME/.nixpkgs/bin"

      # Load user profiles bin
      # "/etc/profiles/per-user/$USER/bin"
    ];

    sessionVariables = {
      EDITOR = "nvim";

      # Apparently nix-direnv or direnv sets this to something weird
      # GNUPGHOME = "~/.gnupg";
      # GPG_FINGERPRINT = "09F62DC067465735";

      TMPDIR = "/tmp";

      ANSIBLE_HOST_KEY_CHECKING = "False";
      ANSIBLE_CONFIG = "$HOME/.ansible.cfg";

      TF_X_HELM_MANIFEST = 1;

      GIT_SSH_COMMAND = "ssh";

      # Disable Claude Code's adaptive thinking heuristic so every turn
      # gets the full thinking budget instead of being shortchanged.
      CLAUDE_CODE_DISABLE_ADAPTIVE_THINKING = "1";
      CLAUDE_CODE_DISABLE_AUTO_MEMORY = "1";
    }
    # rex open sends the URL to the Rex app that owns the calling pane, so
    # links land on whichever Mac I'm sitting at. Wrapped because some tools
    # run $BROWSER as one word. Linux only: a Mac opens its own links already.
    // lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
      BROWSER = "${pkgs.writeShellScript "rex-browser" ''
        # Outside a pane rex guesses a client, which can be the wrong Mac.
        if [ -z "''${REX_BLOCK:-}" ]; then
          # Logs can catch a one-time sign-in link, so print it only to a tty.
          if [ -t 2 ]; then printf '%s\n' "$@" >&2; else echo "rex-browser: not in a Rex pane" >&2; fi
          exit 1
        fi
        exec ${pkgs.rex-cli}/bin/rex --autostart=false open -- "$@"
      ''}";
    };

    # Headless, xdg-open falls back to $BROWSER, so tools that only call
    # xdg-open reach rex too.
    packages = lib.optionals pkgs.stdenv.hostPlatform.isLinux [ pkgs.xdg-utils ];

    language = {
      base = "en_US.UTF-8";
      ctype = "";
    };

    file = {
      ".ansible.cfg".source = ../rc/ansible.cfg;
      ".editorconfig".source = ../rc/editorconfig;
      ".eslintrc.json".source = ../rc/eslintrc.json;
      ".minirc.dfl".source = ../rc/minirc.dfl;
      ".npmrc".source = ../rc/npmrc;
      ".sqliterc".source = ../rc/sqliterc;

      ".ssh/allowed_signers".text = ''
        kristoffer@dalby.cc ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBV4ZjlUvRDs70qHD/Ldi6OTkFpDEFgfbXbqSnaL2Qup
        kristoffer@dalby.cc ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJmukT03vff7EvEQb57NYPvM4TgCVLYcRq4SxE+YOSGx kradalby@dev
      '';

      # Not ~/AGENTS.md: Claude loads that as project instructions on top of
      # ~/.claude/CLAUDE.md in repos without a CLAUDE.md, and Codex stops its
      # walk at the git root, so it only ever read it outside repos.
      ".codex/AGENTS.md".text = agentsContent;

      ".claude/CLAUDE.md".text = agentsContent;

      ".claude/output-styles/ELI5.md".source = ../rc/claude/output-styles/ELI5.md;

      # Stable path for the per-directory dev-env hook. A symlink (not a
      # store path inlined into the seeded-once settings.json) so it tracks
      # the current build on every switch. Hooks registered in home/ai.nix.
      ".claude/hooks/nix-dev-env.sh".source = "${nixDevEnvHook}/bin/nix-dev-env";

      # Same deal for codex. The stable path is what keeps the `/hooks` trust
      # recorded in the mutable config.toml valid across rebuilds and GC.
      ".codex/hooks/nix-dev-env.sh" = lib.mkIf config.my.packages.ai.codex {
        source = "${codexDevEnvHook}/bin/codex-nix-dev-env-hook";
      };
      ".codex/hooks/session-env.sh" = lib.mkIf config.my.packages.ai.codex {
        source = ../pkgs/scripts/codex-session-env.sh;
      };

      ".finicky.js" = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin { source = ../rc/finicky.js; };

      ".vale.ini".text = ''
        # This goes in a file named either `.vale.ini` or `_vale.ini`.
        StylesPath = styles
        MinAlertLevel = suggestion

        # External packages
        Packages = Google, Readability, alex, proselint
        # Only Markdown and .txt files; change to whatever you're using.
        [*.{md,txt}]
        # List of styles to load.
        BasedOnStyles = alex, proselint
      '';
    };
  };

  config.programs = {
    home-manager.enable = true;

    nix-index = {
      enable = true;
      enableFishIntegration = true;
    };

    direnv = {
      enable = true;
      nix-direnv = {
        enable = true;
      };
      # secret_env [-v] — load `VAR  PATH` lines (resolved in parallel via
      # secret-env) into the environment; fails the .envrc if any secret is
      # missing. -v traces resolution (use it in your own repos, not public
      # ones). Usage:
      #   secret_env -v <<'EOF'
      #   TF_VAR_x  infra/x
      #   EOF
      stdlib = ''
        secret_env() {
          local env
          env=$(secret-env "$@") || { log_error "secret_env: secret load failed"; return 1; }
          eval "$env"
        }
      '';
    };

    bat = {
      enable = true;
      config.theme = "Monokai Extended";
    };

    jq.enable = true;

    fzf = {
      enable = true;
      enableFishIntegration = true;

      changeDirWidgetCommand = "${pkgs.fd}/bin/fd --type d";
      defaultCommand = "${pkgs.fd}/bin/fd --type f --strip-cwd-prefix";

      fileWidgetOptions = [
        "--preview '${pkgs.bat}/bin/bat -n --color=always {}'"
        "--bind 'ctrl-/:change-preview-window(down|hidden|)'"
        "--tmux center,85%"
      ];

      tmux = {
        enableShellIntegration = true;
      };
    };

    htop.enable = true;
    aria2.enable = true;
    gpg.enable = true;

    less.enable = true;
    lesspipe.enable = true;
    man.enable = true;
  };
}

# Base AI tool configurations shared across all hosts.
#
# Machine-specific overrides (e.g. corp proxy, custom PATH) should
# import this file and apply lib.recursiveUpdate on top of the
# base attrsets. The shared home/default.nix serialises these to
# JSON via builtins.toJSON and writes them into home.file entries;
# machine configs can lib.mkForce those entries to substitute their
# own merged version.
{
  claudePlugins ? [ ],
  ...
}:
let
  model = import ../common/models.nix;
in
{
  claude = {
    permissions = {
      allow = [ ];
      deny = [ ];
      # Prompt, not deny: pushing is fine once explicitly asked.
      ask = [ "Bash(git push:*)" ];
      defaultMode = "auto";
    };

    # PATH covers NixOS, nix-darwin, and Homebrew locations.
    # Standalone Home Manager hosts (e.g. kradalby-llm) should
    # override with config.home.profileDirectory/bin.
    env = {
      CLAUDE_CODE_DISABLE_AUTO_MEMORY = "1";

      # Pairs with ponytail: ponytail what gets built, caveman how it reads.
      CAVEMAN_DEFAULT_MODE = "full";

      # Launch default. It outranks the `model` key that `/model` saves, so a
      # mid-session switch never becomes the next session's default.
      # `claude --model` still wins, for agents pinned to another model.
      ANTHROPIC_MODEL = "opus[1m]";

      PATH = builtins.concatStringsSep ":" [
        "/run/wrappers/bin"
        "/etc/profiles/per-user/kradalby/bin"
        "/run/current-system/sw/bin"
        "/nix/var/nix/profiles/default/bin"
        "/opt/homebrew/bin"
        "/opt/homebrew/sbin"
        "/usr/local/bin"
        "/usr/bin"
        "/bin"
        "/usr/sbin"
        "/sbin"
      ];
    }
    // (
      if claudePlugins == [ ] then
        { }
      else
        { CLAUDE_CODE_PLUGIN_DIRS = builtins.concatStringsSep ":" (map toString claudePlugins); }
    );

    alwaysThinkingEnabled = true;
    effortLevel = "high";

    # The non-interactive Bash tool never sources the shell rc, so direnv
    # and `nix develop` never activate. This hook runs nix-dev-env.sh (see
    # home/default.nix) on session start, which loads per-directory dev envs
    # via CLAUDE_ENV_FILE: direnv (.envrc) primary, `nix print-dev-env` for a
    # flake.nix as fallback.
    #
    # Re-run on directory changes so Bash follows the active project's dev env.
    # CwdChanged is supported by Claude Code >=2.1.246 and exposes both
    # new_cwd and CLAUDE_ENV_FILE to command hooks.
    hooks = rec {
      SessionStart = [
        {
          hooks = [
            {
              type = "command";
              command = ''bash "$HOME/.claude/hooks/nix-dev-env.sh" || true'';
            }
          ];
        }
      ];
      CwdChanged = SessionStart;

      # Plain goimports (no -local): repos whose linters use no local prefix
      # would flag a split import group. Parse failures are left for the
      # repo's own toolchain to report.
      PostToolUse = [
        {
          matcher = "Edit|MultiEdit|Write";
          hooks = [
            {
              type = "command";
              command = ''f=$(jq -r '.tool_input.file_path // empty'); case "$f" in *.go) goimports -w "$f" 2>/dev/null ;; esac; true'';
            }
          ];
        }
      ];
    };

    # Status bar: renders a unicode progress bar showing context
    # window usage with a marker at the 38% auto-compact threshold.
    statusLine = {
      type = "command";
      command = builtins.concatStringsSep " " [
        "input=$(cat);"
        "used=$(echo \"$input\" | jq -r '.context_window.used_percentage // empty');"
        "[ -z \"$used\" ] && exit 0;"
        "filled=$(printf '%.0f' \"$used\");"
        "total=20;"
        "marker=$((38 * total / 100));"
        "bars=$((filled * total / 100));"
        "bar='';"
        "i=0;"
        "while [ $i -lt $total ]; do"
        "if [ $i -eq $marker ]; then"
        "if [ $i -lt $bars ]; then bar=\"\${bar}▓\"; else bar=\"\${bar}│\"; fi;"
        "elif [ $i -lt $bars ]; then bar=\"\${bar}█\"; else bar=\"\${bar}░\"; fi;"
        "i=$((i+1)); done;"
        "printf 'Context [%s] %s%% (compact@38%%)' \"$bar\" \"$filled\""
      ];
    };
  };

  opencode = {
    "$schema" = "https://opencode.ai/config.json";

    providers.splash = {
      name = "Splash (kratail2)";
      package = "@opencode/ai/providers/openai-compatible";
      settings.baseURL = "https://${model.tailnetHost}/v1";
      models.${model.id} = {
        name = "Qwen4 35B A3B";
        tool_call = true;
        modalities = {
          input = [
            "text"
            "image"
          ];
          output = [ "text" ];
        };
        limit = {
          inherit (model) context output;
        };
        cost = {
          input = 0;
          output = 0;
        };
      };
    };

    permission = {
      # Allow reading from common project/build directories.
      external_directory = {
        "~/go/**" = "allow";
        "~/git/**" = "allow";
        "~/worktrees/**" = "allow";
        "/nix/**" = "allow";
        "/tmp/**" = "allow";
        # macOS maps /tmp to /private/tmp.
        "/private/tmp/**" = "allow";
        # Claude Code stores session data, CLAUDE.md, etc.
        "~/.claude/**" = "allow";
      };
      # Deny edits outside the working tree — these directories
      # are read-only reference material, not targets for changes.
      edit = {
        "~/go/**" = "deny";
        "~/git/**" = "deny";
        "~/worktrees/**" = "deny";
        "/nix/**" = "deny";
      };
    };
  };

  # Codex has no model/provider block here on purpose: signed-in codex picks
  # its own default, and pinning one would drift.
  #
  # Codex reads hooks from both config.toml and hooks.json and warns when
  # definitions are split, so hook definitions go to hooks.json (see codexHooks).
  codex = {
    # Approve for me: sandboxed, escalations go to the auto reviewer.
    default_permissions = ":workspace";
    approval_policy = "on-request";
    approvals_reviewer = "auto_review";
    daybreak = true;
    # Keep daemon lifecycle under Nix management.
    features.daemon_auto_start = false;
    features.hooks = true;
    shell_environment_policy.set.BASH_ENV = "$HOME/.codex/hooks/session-env.sh";
  };

  # ~/.codex/hooks.json — the single hook layer. Other tools may merge their
  # own entries into this file, and the migration keeps them. Codex still needs a one-time `/hooks` trust per entry, which it
  # records in config.toml.
  #
  # Capture the dev env once per thread, including phone-initiated resumes.
  # Bash reads it through BASH_ENV without changing the displayed command.
  codexHooks = {
    hooks.SessionStart = [
      {
        matcher = "^(startup|resume|clear|fork)$";
        hooks = [
          {
            type = "command";
            command = ''"$HOME/.codex/hooks/nix-dev-env.sh"'';
            timeout = 120;
          }
        ];
      }
    ];
  };
}

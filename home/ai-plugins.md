# AI plugins

The `ai-plugins` tack group (`.tack/pins.toml`) supplies every managed client.
`tack update ai-plugins` moves their revisions; no separate version or hash pins
are maintained.

| Client   | Managed components                                                                                         |
| -------- | ---------------------------------------------------------------------------------------------------------- |
| Claude   | All ten plugins through `CLAUDE_CODE_PLUGIN_DIRS` in managed settings, including background instances      |
| Codex    | Ponytail, Superpowers, Caveman, frontend-design, UI/UX Pro Max, and Floorplan                              |
| OpenCode | Native Ponytail, Superpowers, and Caveman plugins; Caveman and design skills; Cavecrew agents and commands |

Claude loads each plugin straight from its store directory, so no link escapes
the plugin; Home Manager's `programs.claude-code.plugins` links them as a dir of
symlinks, which Claude rejects. `checks.claude-plugins` asserts that no plugin
holds a link out of its directory.

Claude-only LSP, agent, and command packages are not installed as empty Codex
plugins, and the Claude-to-Codex bridge is only installed in Claude.

Codex copies local plugins into its own cache. Home Manager activation replaces a
marketplace registration when its pinned source changes, preserves the existing
marketplace identity, and refreshes every managed plugin even if its version did
not change. The legacy duplicate `frontend-design@claude-code-plugins` is removed;
client-owned configuration and other plugins remain intact. Account
connections and hook trust still use Codex's normal setup flow.
Caveman's Codex manifest uses its upstream startup script through `PLUGIN_ROOT`,
so its hook works independently of the session's Git checkout.

A rollback between generations that manage Codex refreshes the older pinned
plugins during activation. A generation predating this module cannot undo
Codex's writable configuration and cache; snapshot `~/.codex` before a live
canary and restore it alongside that generation.

OpenCode loads small entrypoints that import the pinned upstream integrations.
Skills retain their upstream directory layout, and Cavecrew agents use the
upstream OpenCode frontmatter converter. User-installed skills and agents can
coexist with these entries.

The source files are immutable. Caveman's optional Claude Cavecrew model rewrites
need a writable override if those environment variables are used.

## System settings and rollback

Claude managed policy wins over user settings. Effort and thinking are seeded
only for a new user file. OpenCode reads the system layer last, so a declared
server takes precedence over a same-name user or project entry. Codex loads
user settings over system defaults and runs hooks from both sources.

On upgrade, Home Manager compares user settings with the previous generation
and tracked MCP definitions. It skips commented OpenCode JSON with a warning
and retains the MCP state. To retry, save a backup, convert the file to strict
JSON and switch again. Review any leftover preferences against the old seed.

On macOS and standalone Ubuntu, the installer refuses to replace an existing
file unless it matches its adjacent `.dotfiles` copy. Before rolling back to a
generation without the layer, stop the clients. Compare each file with its
copy using `cmp`. Remove only matching pairs, then switch to the old generation
and restore any user configuration snapshots. Otherwise system hooks can
run alongside restored user hooks. Preserve changed files for manual review.

- Codex uses `/etc/codex/config.toml` and `/etc/codex/hooks.json`.
- Ubuntu uses `/etc/claude-code/managed-settings.json` and `/etc/opencode/opencode.json`.
- macOS uses `/Library/Application Support/ClaudeCode/managed-settings.json`
  and `/Library/Application Support/opencode/opencode.json`. On `kratail2`
  only OpenCode is managed.

NixOS manages system files through `environment.etc`.

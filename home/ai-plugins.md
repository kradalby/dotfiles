# AI plugins

The `ai-plugins` tack group (`.tack/pins.toml`) supplies every managed client.
`tack update ai-plugins` moves their revisions; no separate version or hash pins
are maintained.

| Client   | Managed components                                                                                          |
| -------- | ----------------------------------------------------------------------------------------------------------- |
| Claude   | All ten plugins from `CLAUDE_CODE_PLUGIN_DIRS` in `~/.claude/settings.json`, including background instances |
| Codex    | Ponytail, Superpowers, Caveman, frontend-design, UI/UX Pro Max, and Floorplan                               |
| OpenCode | Native Ponytail, Superpowers, and Caveman plugins; Caveman and design skills; Cavecrew agents and commands  |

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

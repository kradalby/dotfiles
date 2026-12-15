{ pkgs }:
let
  manifests = map (plugin: "${plugin}/.claude-plugin/plugin.json") pkgs.claude-plugins;
in
pkgs.runCommand "claude-plugin-tests" { nativeBuildInputs = [ pkgs.jq ]; } ''
  jq -se 'length == 10 and (map(.name) | unique | length) == 10' \
    ${pkgs.lib.escapeShellArgs manifests}
  jq -e '.name == "gopls-lsp" and .lspServers.gopls.command == "gopls"
    and .lspServers.gopls.extensionToLanguage[".go"] == "go"' \
    ${builtins.head manifests}
  # Claude Code drops any plugin path that resolves outside its plugin dir.
  for p in ${pkgs.lib.escapeShellArgs pkgs.claude-plugins}; do
    test -f "$p/.claude-plugin/plugin.json"
    root=$(realpath "$p")
    while IFS= read -r -d "" l; do
      case $(realpath -m "$l") in
      "$root" | "$root"/*) ;;
      *) echo "$l escapes $p" >&2; exit 1 ;;
      esac
    done < <(find "$p"/ -type l -print0)
  done
  touch $out
''

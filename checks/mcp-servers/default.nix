{ pkgs }:
let
  home = "/tmp/mcp-servers-test";
  hub = import ../../metadata/mcp.nix;
  # Records `codex mcp` calls instead of editing a real config.toml.
  codex = pkgs.writeShellScriptBin "codex" ''echo "$*" >>${home}/codex.log'';
  activation =
    extraServers:
    pkgs.writeShellScript "mcp" ''
      set -euo pipefail
      run() { "$@"; }
      ${(import ../../home/mcp.nix {
        pkgs = pkgs // {
          master.codex = codex;
          stdenv.hostPlatform = {
            isDarwin = true;
            isLinux = false;
          };
        };
        lib = pkgs.lib // {
          hm.dag.entryAfter = _: data: { inherit data; };
        };
        config = {
          home.homeDirectory = home;
          xdg.stateHome = "${home}/.local/state";
          my.mcp = {
            hub = true;
            work = false;
            inherit extraServers;
          };
        };
      }).config.home.activation.mcpServers.data
      }
    '';
  first = activation { foo.url = "http://foo.invalid/mcp"; };
  renamed = activation { bar.url = "http://bar.invalid/mcp"; };
  groups = map (g: "hub-${g}") (builtins.attrNames hub.groups);
  want =
    extra: builtins.toJSON (builtins.sort builtins.lessThan (groups ++ [ "playwright" ] ++ extra));
  desktop = "${home}/Library/Application Support/Claude/claude_desktop_config.json";
in
pkgs.runCommand "mcp-servers-test" { nativeBuildInputs = [ pkgs.jq ]; } ''
  mkdir -p ${home}/.config/opencode ${home}/.codex "$(dirname "${desktop}")"
  echo '{"other":1,"mcpServers":{"mine":{"command":"keep"},"picnic":{"url":"x"}}}' >${home}/.claude.json
  echo '{"other":1,"mcp":{"grafana":{"type":"remote","url":"x"},"servers":{"mine":{"type":"local"}}}}' >${home}/.config/opencode/opencode.json
  echo '{"mcpServers":{"superlogical":{"command":"npx"}}}' >"${desktop}"

  bash ${first}
  jq -e '.other == 1 and (.mcpServers | keys) == (${want [ "foo" ]} + ["mine"] | sort)' ${home}/.claude.json
  jq -e '.mcpServers["hub-dev"] == {type:"http",url:"${hub.url}/mcp/dev"}' ${home}/.claude.json
  jq -e '.other == 1 and (.mcp | keys) == ["servers"] and (.mcp.servers | keys) == (${want [ "foo" ]} + ["mine"] | sort)' \
    ${home}/.config/opencode/opencode.json
  jq -e '.mcpServers["hub-infra"].args[-1] == "${hub.url}/mcp/infra" and (.mcpServers | has("superlogical") | not)' "${desktop}"
  grep -q '^mcp remove picnic' ${home}/codex.log
  grep -q '^mcp add hub-dev --url ${hub.url}/mcp/dev' ${home}/codex.log

  # Second run changes nothing, codex is not called again.
  before=$(sha256sum ${home}/.claude.json ${home}/.config/opencode/opencode.json "${desktop}" ${home}/codex.log)
  bash ${first}
  test "$before" = "$(sha256sum ${home}/.claude.json ${home}/.config/opencode/opencode.json "${desktop}" ${home}/codex.log)"

  # A renamed server leaves no stale entry behind.
  bash ${renamed}
  jq -e '(.mcpServers | keys) == (${want [ "bar" ]} + ["mine"] | sort)' ${home}/.claude.json
  grep -q '^mcp remove foo' ${home}/codex.log
  touch $out
''

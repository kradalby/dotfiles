{ pkgs }:
let
  home = "/tmp/mcp-servers-test";
  hub = import ../../metadata/mcp.nix;
  # Claude Desktop is the one client whose own file still gets patched.
  activation =
    extraServers:
    pkgs.writeShellScript "mcp" ''
      set -euo pipefail
      run() { "$@"; }
      ${(import ../../home/mcp.nix {
        pkgs = pkgs // {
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
            hubGroups = builtins.attrNames hub.groups;
            work = false;
            inherit extraServers;
          };
        };
      }).config.home.activation.mcpServers.content.data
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
  mkdir -p "$(dirname "${desktop}")"
  echo '{"other":1,"mcpServers":{"mine":{"command":"keep"}}}' >"${desktop}"

  bash ${first}
  jq -e '.other == 1 and (.mcpServers | keys) == (${want [ "foo" ]} + ["mine"] | sort)' "${desktop}"
  jq -e '.mcpServers["hub-infra"].args[-1] == "${hub.url}/mcp/infra"' "${desktop}"

  # Second run changes nothing.
  before=$(stat -c %i:%Y "${desktop}")
  bash ${first}
  test "$before" = "$(stat -c %i:%Y "${desktop}")"

  # A renamed server leaves no stale entry behind.
  bash ${renamed}
  jq -e '(.mcpServers | keys) == (${want [ "bar" ]} + ["mine"] | sort)' "${desktop}"
  touch $out
''

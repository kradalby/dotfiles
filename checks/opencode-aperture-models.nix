{ pkgs }:
let
  # A route-duplicated chat model plus one served only over Messages.
  catalog = (pkgs.formats.json { }).generate "aperture-models.json" {
    data = [
      {
        id = "zai/glm-5.3";
        supported_endpoints = [ "/v1/chat/completions" ];
        context_window_tokens = 1000000;
        max_output_tokens = 128000;
      }
      {
        id = "zai/glm-5.3";
        supported_endpoints = [ "/v1/chat/completions" ];
      }
      {
        id = "anthropic/messages-only";
        supported_endpoints = [ "/v1/messages" ];
      }
    ];
  };
in
pkgs.runCommand "opencode-aperture-models"
  {
    nativeBuildInputs = [
      pkgs.master.opencode
      pkgs.python3
      pkgs.jq
    ];
  }
  ''
    export HOME="$TMPDIR" XDG_CONFIG_HOME="$TMPDIR/.config" XDG_CACHE_HOME="$TMPDIR/.cache"
    export OPENCODE_DISABLE_MODELS_FETCH=true
    mkdir -p "$XDG_CONFIG_HOME/opencode/plugin" srv/v1
    cp ${../pkgs/scripts/opencode-aperture-models.js} "$XDG_CONFIG_HOME/opencode/plugin/"
    cp ${catalog} srv/v1/models
    python3 -m http.server -b 127.0.0.1 -d srv 8765 &
    catalog_pid=$!
    until python3 -c 'import socket; socket.create_connection(("127.0.0.1", 8765))' 2>/dev/null; do sleep 0.1; done

    export OPENCODE_PASSWORD=aperture-check
    aperture() (
      APERTURE_URL=$1 opencode serve --hostname 127.0.0.1 --port 8766 >&2 &
      server_pid=$!
      trap 'kill "$server_pid" 2>/dev/null || true; wait "$server_pid" || true' EXIT

      # The server accepts requests before it has loaded provider plugins.
      deadline=$((SECONDS + 120))
      while ((SECONDS < deadline)) && kill -0 "$server_pid"; do
        if timeout 10 opencode api model.list --server http://127.0.0.1:8766 >models.json &&
          jq -ce '[.data[] | select(.providerID == "aperture-openai-compatible") | {id, limit}] | select(length > 0)' models.json; then
          return 0
        fi
        sleep 1
      done
      return 1
    )
    aperture http://127.0.0.1:8765 >live
    test "$(cat live)" = '[{"id":"zai/glm-5.3","limit":{"context":1000000,"output":128000}}]'
    kill "$catalog_pid"
    wait "$catalog_pid" || true

    # Unreachable Aperture: the cached catalog still serves.
    aperture http://127.0.0.1:1 >cached
    cmp live cached
    touch "$out"
  ''

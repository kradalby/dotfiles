{
  pkgs,
  headscale,
  packages ? null,
}:
let
  lib = pkgs.lib;
  runtime = "/build/headscale-uis";
  upstream = "127.0.0.1:41208";
  host = name: "${name}.dalby.ts.net";
  root = pkgs.writeTextDir "index.html" "<!doctype html><title>console fixture</title>";
  fixtures = lib.genAttrs [ "first" "second" ] (name: {
    inherit root;
    host = host name;
    entry = "/";
  });
  consoles =
    fixtures
    // lib.optionalAttrs (packages != null) (
      lib.mapAttrs (
        name: definition:
        definition
        // {
          host = host name;
        }
        // (
          if definition.static or false then
            { root = "${packages.${name}}/share"; }
          else
            { socket = "${runtime}/${name}.sock"; }
        )
      ) (import ./consoles.nix)
    );
  config = import ./gateway.nix {
    inherit
      pkgs
      consoles
      runtime
      upstream
      ;
    healthPort = 41209;
  };
  policy = pkgs.writeText "file-policy.json" ''{"acls":[{"action":"accept","src":["*"],"dst":["*:*"]}]}'';
  headscaleConfig = pkgs.writeText "disposable-headscale.json" (
    builtins.toJSON {
      server_url = "http://${upstream}";
      listen_addr = upstream;
      metrics_listen_addr = "127.0.0.1:0";
      unix_socket = "${runtime}/headscale.sock";
      noise.private_key_path = "${runtime}/noise.key";
      prefixes.v4 = "100.64.0.0/10";
      database = {
        type = "sqlite";
        sqlite.path = "${runtime}/headscale.db";
      };
      policy = {
        mode = "file";
        path = toString policy;
      };
      dns = {
        magic_dns = false;
        override_local_dns = false;
      };
      derp = {
        urls = [ ];
        auto_update_enabled = false;
        server = {
          enabled = true;
          region_id = 999;
          region_code = "test";
          region_name = "Disposable test";
          private_key_path = "${runtime}/derp.key";
          stun_listen_addr = "127.0.0.1:0";
        };
      };
      disable_check_updates = true;
    }
  );
  headplaneConfig = pkgs.writeText "test-headplane.yaml" (
    builtins.toJSON {
      server = {
        base_path = "/admin";
        base_url = "https://${host "headplane"}";
        cookie_secret_path = "${runtime}/cookie-secret";
        cookie_secure = true;
        proxy_auth.enabled = true;
        data_path = "${runtime}/headplane";
      };
      headscale = {
        url = "http://localhost";
        api_key = "tailnet-managed";
      };
    }
  );
  browserTest = lib.optionalString (packages != null) ''
    export HEADSCALE_UI_API_SOCKET="$runtime/api.sock"
    mkdir -p "$runtime/headplane" "$runtime/panel"
    openssl rand -hex 16 | tr -d '\n' > "$runtime/cookie-secret"
    openssl rand -hex 32 > "$runtime/panel/key"
    HEADPLANE_CONFIG_PATH=${headplaneConfig} HEADSCALE_UI_SOCKET="$runtime/headplane.sock" \
      ${lib.getExe packages.headplane} >headplane.log 2>&1 &
    children+=("$!")
    (
      cd ${packages.headcontrol}/share/headcontrol
      HEADSCALE_UI_SOCKET="$runtime/headcontrol.sock" ${lib.getExe packages.headcontrol} -db "$runtime/headcontrol.db"
    ) >headcontrol.log 2>&1 &
    children+=("$!")
    (
      cd "$runtime/panel"
      export JWT_SECRET_FILE="$runtime/panel/key"
      export FRONTEND_DIR="${packages.headscale-panel-frontend}/share"
      export SYSTEM_BASE_URL="https://${host "headscale-panel"}"
      HEADSCALE_UI_SOCKET="$runtime/headscale-panel.sock" ${lib.getExe packages.headscale-panel}
    ) >headscale-panel.log 2>&1 &
    children+=("$!")
    for name in headplane headcontrol headscale-panel; do
      curl --silent --fail --retry 20 --retry-delay 1 --retry-all-errors \
        "http://127.0.0.1:41209/$name" >/dev/null || { cat "$name.log"; exit 1; }
    done
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -noenc \
      -keyout "$runtime/test.key" -out "$runtime/test.crt" -days 1 \
      -subj '/CN=*.dalby.ts.net' -addext 'subjectAltName=DNS:*.dalby.ts.net'
    export PLAYWRIGHT_DRIVER=${pkgs.playwright-driver}
    export FONTCONFIG_FILE=${pkgs.makeFontsConf { fontDirectories = [ pkgs.dejavu_fonts ]; }}
    export XDG_DATA_HOME="$runtime/browser-data"
    export XDG_CACHE_HOME="$runtime/browser-cache"
    export PLAYWRIGHT_BROWSERS_PATH=${
      pkgs.playwright-driver.selectBrowsers {
        withChromium = false;
        withFirefox = false;
        withWebkit = false;
        withFfmpeg = false;
      }
    }
    DEBUG=pw:browser node ${./test-browser.cjs} "$runtime" >browser.log 2>&1 ||
      { cat browser.log headplane.log headcontrol.log headscale-panel.log; exit 1; }
    grep 'fresh browser' browser.log
  '';
in
pkgs.runCommand
  (if packages == null then "headscale-ui-gateway-test" else "headscale-ui-browser-test")
  {
    nativeBuildInputs = [
      headscale
      pkgs.nginx
      pkgs.curl
      pkgs.jq
    ]
    ++ lib.optionals (packages != null) [
      pkgs.nodejs
      pkgs.openssl
    ];
    GOMAXPROCS = "2";
  }
  ''
    umask 077
    runtime=${runtime}
    mkdir -p "$runtime/ingress"
    export HEADSCALE_UNIX_SOCKET="$runtime/headscale.sock"
    headscale serve --config ${headscaleConfig} >headscale.log 2>&1 &
    headscale_pid=$!
    children=("$headscale_pid")
    trap 'kill "''${children[@]}" 2>/dev/null || true' EXIT
    for ((attempt=0; attempt<100; attempt++)); do
      if curl --silent --fail http://${upstream}/health >/dev/null; then break; fi
      if ! kill -0 "$headscale_pid"; then cat headscale.log; exit 1; fi
      sleep .1
    done
    bash ${./key.sh} "$runtime" create
    nginx -e stderr -c ${config} &
    gateway_pid=$!
    children+=("$gateway_pid")
    for ((attempt=0; attempt<100; attempt++)); do
      if curl --silent --fail http://127.0.0.1:41209/headscale-api >/dev/null; then break; fi
      if ! kill -0 "$gateway_pid"; then exit 1; fi
      sleep .1
    done
    bash ${./test-gateway.sh} http://${upstream} "$runtime/ingress/first.sock" "$runtime/ingress/second.sock" ${host "first"} ${host "second"}
    ${browserTest}
    bash ${./key.sh} "$runtime" revoke
    [[ $(curl -sS -o /dev/null -w '%{http_code}' http://127.0.0.1:41209/headscale-api) == 401 ]]
    touch "$out"
  ''

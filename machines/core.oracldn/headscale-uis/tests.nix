{ pkgs, inputs }:
let
  inherit (pkgs) unstable;
  browsers = unstable.playwright-driver.selectBrowsers {
    withChromium = false;
    withFirefox = false;
    withWebkit = false;
    withFfmpeg = false;
  };
  runBrowser = pkgs.writeShellScript "headscale-ui-browser" ''
    set -eu
    runtime=/run/headscale-uis
    ${pkgs.openssl}/bin/openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -noenc \
      -keyout "$runtime/test.key" -out "$runtime/test.crt" -days 1 \
      -subj '/CN=*.dalby.ts.net' -addext 'subjectAltName=DNS:*.dalby.ts.net'
    export PLAYWRIGHT_DRIVER=${unstable.playwright-driver}
    export PLAYWRIGHT_BROWSERS_PATH=${browsers}
    export FONTCONFIG_FILE=${unstable.makeFontsConf { fontDirectories = [ unstable.dejavu_fonts ]; }}
    exec ${unstable.nodejs}/bin/node ${./test-browser.cjs} "$runtime"
  '';
in
pkgs.testers.runNixOSTest {
  name = "headscale-uis";
  node.specialArgs = { inherit inputs; };
  nodes.machine =
    { lib, ... }:
    {
      imports = [
        inputs.tailscale.nixosModules.default
        inputs.headscale.nixosModules.testkit
        ./default.nix
      ];
      services.headscale.settings = {
        listen_addr = lib.mkForce "127.0.0.1:8080";
        policy = {
          mode = lib.mkForce "file";
          path = pkgs.writeText "policy.hujson" ''{"acls":[]}'';
        };
      };
      systemd.services.headscale.environment.HEADSCALE_DEBUG_INSECURE_TLS_LISTEN_ADDR = lib.mkForce "";
      environment.systemPackages = [
        pkgs.curl
        pkgs.jq
      ];
      virtualisation = {
        memorySize = 3072;
        cores = 2;
      };
    };
  testScript = ''
    import json

    machine.start()
    machine.wait_for_unit("headscale-ui-gateway.service")
    for url in "${builtins.concatStringsSep " " (import ./health.nix).targets}".split():
        machine.wait_until_succeeds(f"${pkgs.curl}/bin/curl -fsSo /dev/null {url}", timeout=60)
    ingress = "/run/headscale-uis/ingress"
    machine.succeed(
        "bash ${./test-gateway.sh} http://127.0.0.1:8080 "
        f"{ingress}/headscale-web.sock {ingress}/headscale-munmun.sock "
        "headscale-web.dalby.ts.net headscale-munmun.dalby.ts.net"
    )
    print(machine.succeed("${runBrowser}", timeout=360))
    old_id = machine.succeed("cat /run/headscale-ui-key/key-id").strip()
    machine.succeed("systemctl restart headscale-ui-gateway")
    current_id = machine.succeed("cat /run/headscale-ui-key/key-id").strip()
    ids = {str(key["id"]) for key in json.loads(machine.succeed("headscale api keys list -o json"))}
    assert current_id in ids and old_id not in ids
  '';
}

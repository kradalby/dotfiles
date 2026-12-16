{ pkgs, inputs }:
let
  inherit (pkgs) unstable;
  browsers = unstable.playwright-driver.selectBrowsers {
    withChromium = false;
    withFirefox = false;
    withWebkit = false;
    withFfmpeg = false;
  };
  backendPorts = builtins.map (console: console.port) (
    builtins.filter (console: console ? port) (builtins.attrValues (import ./consoles.nix))
  );
  testRuntime = "/var/lib/headscale-ui-test";
  credentials = "/var/lib/headscale-ui-credentials";
  backends = "headplane headscale-panel headscale-yoofi panescale";
  seed = pkgs.writeShellScript "headscale-ui-test-seed" ''
    set -eu
    umask 077
    mkdir -p ${testRuntime}
    headscale users create shared-ui-state >/dev/null
    for node in shared-ui-node shared-tagged-node; do
      request="hskey-authreq-$(${pkgs.openssl}/bin/openssl rand -hex 12)"
      headscale debug create-node --name "$node" --key "$request" >/dev/null
      headscale auth register "$request" shared-ui-state >/dev/null
    done
    headscale nodes tags set shared-tagged-node tag:ui-test --force >/dev/null
    headscale api keys create --expiry 1h --output json | jq -er .key > ${testRuntime}/api-key
    printf 'header = "Authorization: Bearer %s"\n' "$(cat ${testRuntime}/api-key)" > ${testRuntime}/test-auth.curl
  '';
  rotate = pkgs.writeShellScript "headscale-ui-test-rotate" ''
    set -euo pipefail
    umask 077
    key=${credentials}/headscale-api-key
    old=$(cut -d- -f3 "$key")
    touch -d '301 days ago' "$key"
    systemctl restart headscale-ui-key
    # Joins the restart that the key unit propagates, so the consoles are settled on return.
    systemctl start ${backends}
    ! cmp -s "$key" ${testRuntime}/headscale-api-key
    headscale api keys delete --force "$old" >/dev/null
    printf 'header = "Authorization: Bearer %s"\n' "$(cat ${testRuntime}/headscale-api-key)" > ${testRuntime}/revoked-auth.curl
    [[ $(curl -sS -o /dev/null -w '%{http_code}' -K ${testRuntime}/revoked-auth.curl http://127.0.0.1:8080/api/v1/user) == 401 ]]
  '';
  runBrowser = pkgs.writeShellScript "headscale-ui-browser" ''
    set -eu
    umask 077
    ${pkgs.openssl}/bin/openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -noenc \
      -keyout ${testRuntime}/test.key -out ${testRuntime}/test.crt -days 1 \
      -subj '/CN=*.dalby.ts.net' -addext 'subjectAltName=DNS:*.dalby.ts.net'
    export PLAYWRIGHT_DRIVER=${unstable.playwright-driver}
    export PLAYWRIGHT_BROWSERS_PATH=${browsers}
    export FONTCONFIG_FILE=${unstable.makeFontsConf { fontDirectories = [ unstable.dejavu_fonts ]; }}
    exec ${unstable.nodejs}/bin/node ${./test-browser.cjs} ${testRuntime} "$@"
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
          path = pkgs.writeText "policy.hujson" ''{"acls":[],"tagOwners":{"tag:ui-test":[]}}'';
        };
      };
      systemd.services.headscale.environment.HEADSCALE_DEBUG_INSECURE_TLS_LISTEN_ADDR = lib.mkForce "";
      environment.systemPackages = [
        pkgs.curl
        pkgs.jq
      ];
      networking.firewall.allowedTCPPorts = backendPorts;
      virtualisation = {
        memorySize = 3072;
        cores = 2;
      };
    };
  nodes.peer.environment.systemPackages = [ pkgs.curl ];
  testScript = ''
    start_all()
    machine.wait_for_unit("headscale.service")
    machine.wait_for_unit("headscale-ui-gateway.service")
    for service in "${backends}".split():
        machine.wait_for_unit(f"{service}.service")
    machine.succeed("${seed}")
    nodes = "curl -fsS -K ${testRuntime}/test-auth.curl http://127.0.0.1:8080/api/v1/node"
    tagged_id = machine.succeed(f"{nodes} | jq -er '.nodes[] | select(.name == \"shared-tagged-node\").id'").strip()
    # Headscale adds a synthetic owner for tagged machines to the list response.
    machine.succeed(f"{nodes}/{tagged_id} | jq -e '.node.user == null and .node.tags == [\"tag:ui-test\"]'")
    for url in "${builtins.concatStringsSep " " (import ./health.nix).targets}".split():
        machine.wait_until_succeeds(f"curl -fsSo /dev/null {url}", timeout=60)
    peer.wait_until_succeeds("ping -c 1 machine", timeout=30)
    for port in ${builtins.toJSON backendPorts}:
        peer.fail(f"curl -sS --max-time 2 http://machine:{port}/")
        machine.fail(f"runuser -u nobody -- curl -sS --max-time 2 http://127.0.0.1:{port}/")
    for user in "${backends}".split():
        machine.succeed(f"runuser -u {user} -- curl -fsSo /dev/null --max-time 5 http://127.0.0.1:8080/health")
        machine.fail(f"runuser -u {user} -- curl -sSo /dev/null --max-time 2 http://127.0.0.1:63485/headscale-api")
    machine.succeed("bash ${./test-gateway.sh} http://127.0.0.1:8080 ${testRuntime}")
    machine.succeed("curl -fsSI http://127.0.0.1:63485/panescale | grep -qi 'content-type: image/gif'")
    print(machine.succeed("${runBrowser}", timeout=360))
    machine.succeed("headscale users list --output json | jq -e 'map(.name) | contains([\"browser-headscale-admin\",\"browser-headplane\",\"browser-panescale\",\"browser-yoofi\"]) and (index(\"rejected-guru-write\") == null)'")
    secret_files = ["headscale-api-key", "headscale-panel-password", "headscale-yoofi-password"]
    def check_journal():
        patterns = " ".join(f"-f ${credentials}/{name}" for name in secret_files)
        machine.succeed(f"! journalctl --no-pager -o cat | grep -qF {patterns} -f ${testRuntime}/api-key")
    check_journal()
    machine.succeed("test $(stat -c '%U:%a' ${credentials}) = root:700")
    for name in secret_files:
        machine.succeed(f"test $(stat -c '%U:%a' ${credentials}/{name}) = root:600")
        for user in ["nobody", "headscale-ui-gateway", *"${backends}".split()]:
            machine.fail(f"runuser -u {user} -- test -r ${credentials}/{name}")
        machine.succeed(f"cp -p ${credentials}/{name} ${testRuntime}/{name}")
    machine.fail("cmp -s ${credentials}/headscale-panel-password ${credentials}/headscale-yoofi-password")
    machine.succeed("runuser -u nobody -- test ! -r /var/lib/headscale-panel/encryption-key")
    machine.succeed("runuser -u nobody -- test ! -r /var/lib/headscale-yoofi/encryption-key")
    machine.succeed("runuser -u nobody -- test ! -r /var/lib/headscale-yoofi/database.db")
    # A stranger on a stopped console's port gets no gateway traffic.
    machine.succeed("systemctl stop panescale")
    machine.succeed("systemd-run --unit=stranger --uid=nobody -p StandardOutput=file:${testRuntime}/stranger ${pkgs.python3}/bin/python3 -u -m http.server 63490 --bind 127.0.0.1")
    machine.wait_until_succeeds("ss -ltn | grep -q ':63490 '", timeout=10)
    machine.fail("runuser -u headscale-ui-gateway -- curl -sSo /dev/null --max-time 3 http://127.0.0.1:63490/")
    machine.succeed("! grep -q GET ${testRuntime}/stranger")
    machine.shutdown()
    machine.start()
    machine.wait_for_unit("headscale-ui-gateway.service")
    for name in secret_files:
        machine.succeed(f"cmp -s ${testRuntime}/{name} ${credentials}/{name}")
    machine.succeed("${rotate}")
    for name in secret_files[1:]:
        machine.succeed(f"cmp -s ${testRuntime}/{name} ${credentials}/{name}")
    print(machine.succeed("${runBrowser} server", timeout=180))
    check_journal()
  '';
}

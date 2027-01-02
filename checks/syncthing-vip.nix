# The port that Prometheus scrapes answers /metrics and nothing else of the GUI.
{ pkgs, inputs }:
pkgs.testers.runNixOSTest {
  name = "syncthing-vip";

  nodes.machine = {
    imports = [
      inputs.tailscale.nixosModules.default
      ../common/syncthing-vip.nix
    ];
    my.syncthingVips.syncthing-test = { };
    services.syncthing = {
      enable = true;
      guiAddress = "127.0.0.1:8384";
      settings.gui.insecureAdminAccess = true;
    };
  };

  testScript = ''
    machine.wait_for_unit("nginx.service")
    machine.wait_until_succeeds("curl -sf http://127.0.0.1:8384/rest/noauth/health")
    machine.wait_until_succeeds("curl -sf http://127.0.0.1:8394/metrics | grep -q ^syncthing_")

    for path in ["/", "/rest/config", "/rest/system/status", "/metrics/../rest/config", "/metrics/"]:
        code = machine.succeed(
            f"curl -s --path-as-is -o /dev/null -w '%{{http_code}}' 'http://127.0.0.1:8394{path}'"
        )
        assert code == "404", f"{path}: {code}"
  '';
}

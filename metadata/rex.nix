# The Rex hosts every machine of kradalby's lists: label = tailnet name.
rec {
  # Beside Serve's 7297. Serve does not say which tagged device is calling.
  port = 7298;

  hosts = [
    "dev-giga"
    "dev-ldn"
  ];

  # init.lua for a machine. `self` stays out of its own list.
  config =
    self:
    builtins.concatStringsSep "" (
      map (host: ''
        rex.host({ label = "${host}", endpoint = "http://${host}.dalby.ts.net:${toString port}" })
      '') (builtins.filter (host: host != self) hosts)
    );
}

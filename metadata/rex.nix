# Which Rex hosts each of kradalby's machines lists.
let
  # Beside Serve's 7297. Serve does not say which tagged device is calling.
  port = 7298;

  endpoints = {
    dev-giga = "http://dev-giga.dalby.ts.net:${toString port}";
    dev-ldn = "http://dev-ldn.dalby.ts.net:${toString port}";
    # Rex's own tailnet nodes, not the machines' tailscaled.
    kradalby-llm = "https://kradalby-llm-rex.dalby.ts.net";
    krair = "https://krair-rex.dalby.ts.net";
    kratail2 = "https://kratail2-rex.dalby.ts.net";
  };

  common = [
    "dev-giga"
    "dev-ldn"
  ];

  lists = {
    # Dev boxes reach each other and nothing else, see the tailnet policy.
    dev-giga = common;
    dev-ldn = common;
    krair = common ++ [
      "kratail2"
      "kradalby-llm"
    ];
    kratail2 = common ++ [
      "krair"
      "kradalby-llm"
    ];
  };
in
{
  inherit port;

  # init.lua for a machine, which stays out of its own list.
  config =
    self:
    builtins.concatStringsSep "" (
      map (host: ''
        rex.host({ label = "${host}", endpoint = "${endpoints.${host}}" })
      '') (builtins.filter (host: host != self) lists.${self})
    );
}

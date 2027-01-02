# Which Rex hosts each of kradalby's machines lists.
let
  # Beside Serve's 7297. Serve does not say which tagged device is calling.
  port = 7298;

  endpoints = {
    # Serve, which admits the owner's login only.
    deploy-giga = "https://deploy-giga.dalby.ts.net:7297";
    dev-giga = "http://dev-giga.dalby.ts.net:${toString port}";
    dev-ldn = "http://dev-ldn.dalby.ts.net:${toString port}";
    # Rex's own tailnet nodes, not the machines' tailscaled.
    kradalby-llm = "https://kradalby-llm-rex.dalby.ts.net";
    krair = "https://krair-rex.dalby.ts.net";
    kratail2 = "https://kratail2-rex.dalby.ts.net";
  };

  # Top first. Rex itself still sorts them by name.
  laptops = [
    "krair"
    "kratail2"
    "deploy-giga"
    "dev-giga"
    "dev-ldn"
    "kradalby-llm"
  ];

  # They reach each other and nothing else, see the tailnet policy. deploy.giga
  # reaches them, and is not in their list: they do not reach it.
  devBoxes = [
    "dev-giga"
    "dev-ldn"
  ];

  lists = {
    deploy-giga = devBoxes;
    dev-giga = devBoxes;
    dev-ldn = devBoxes;
    krair = laptops;
    kratail2 = laptops;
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

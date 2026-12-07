let
  healthPort = 63485;
  url = name: "http://127.0.0.1:${toString healthPort}/${name}";
  consoleTargets = builtins.mapAttrs (name: _: url name) (import ./consoles.nix);
in
{
  inherit healthPort consoleTargets;
  targets = [ (url "headscale-api") ] ++ builtins.attrValues consoleTargets;
}

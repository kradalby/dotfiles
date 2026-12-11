{
  inherit (import ../modules/splash/models-manifest.nix) id;
  context = 131072;
  output = 8192;
  tailnetHost = "ollama.dalby.ts.net";
}

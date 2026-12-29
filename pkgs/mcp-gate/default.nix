{
  lib,
  buildGoModule,
}:
buildGoModule {
  pname = "mcp-gate";
  version = "0.1.0";

  src = ./.;

  vendorHash = "sha256-IRwuN0PLtnVDgXnGg07jh7dj3gDDIU1AggpHWpHt1ao=";

  env.CGO_ENABLED = 0;

  meta = {
    description = "Limits MCPHub access per group with tailnet grants";
    license = lib.licenses.eupl12;
    mainProgram = "mcp-gate";
  };
}

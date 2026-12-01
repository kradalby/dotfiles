{
  src,
  version,
  lib,
  buildGoModule,
}:
# Own derivation: nixpkgs' reads src.rev, which a tack pin lacks, and lags
# upstream's http transport.
buildGoModule (finalAttrs: {
  pname = "github-mcp-server";
  inherit src version;

  vendorHash = "sha256-xe11l2K2Zg1PmXEbnnPlIVHcOZJ0ucOpjq5ygJnxQUU=";

  subPackages = [ "cmd/github-mcp-server" ];

  ldflags = [
    "-s"
    "-w"
    "-X=main.version=${finalAttrs.version}"
  ];

  meta = {
    changelog = "https://github.com/github/github-mcp-server/releases/tag/v${finalAttrs.version}";
    description = "GitHub's official MCP Server";
    homepage = "https://github.com/github/github-mcp-server";
    license = lib.licenses.mit;
    mainProgram = "github-mcp-server";
  };
})

{
  src,
  version,
  lib,
  buildGoModule,
}:
buildGoModule (finalAttrs: {
  pname = "jmap-mcp";
  inherit src version;

  # Upstream only moves a mail, which drops its label folders.
  patches = [ ./labels.patch ];

  vendorHash = "sha256-EdJ8KpV9m8qmeaYMlzmnBLzJ6agIkxkw4gECZeR/Us0=";

  env.CGO_ENABLED = 0;
  ldflags = [
    "-s"
    "-w"
  ];

  # The rest need Docker, a keyring or a network.
  checkPhase = ''
    runHook preCheck
    go test ./internal/tools
    runHook postCheck
  '';

  meta = {
    description = "MCP server for JMAP mailboxes";
    homepage = "https://github.com/kOlapsis/jmap-mcp";
    changelog = "https://github.com/kOlapsis/jmap-mcp/releases/tag/v${finalAttrs.version}";
    license = lib.licenses.asl20;
    mainProgram = "jmap-mcp";
  };
})

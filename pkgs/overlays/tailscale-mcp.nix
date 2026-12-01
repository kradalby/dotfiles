{
  src,
  version,
  lib,
  rustPlatform,
}:
# TODO: community MCP — check periodically for an official alternative
rustPlatform.buildRustPackage {
  pname = "tailscale-mcp";
  inherit src version;

  # Deps from the pinned Cargo.lock: a version bump needs no hash.
  cargoLock.lockFile = "${src}/Cargo.lock";

  cargoBuildFlags = [
    "-p"
    "tailscale-mcp"
  ];
  cargoTestFlags = [
    "-p"
    "tailscale-mcp"
  ];

  meta = {
    description = "MCP server for the Tailscale API and local tailscale CLI";
    homepage = "https://github.com/tailscale-mcp/tailscale-mcp";
    license = lib.licenses.asl20;
    mainProgram = "tailscale-mcp";
  };
}

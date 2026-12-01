{
  src,
  version,
  lib,
  buildNpmPackage,
  importNpmLock,
}:
# TODO: community MCP — check periodically for an official alternative
buildNpmPackage {
  pname = "mcp-uptime-kuma";
  inherit src version;

  # Deps from the pinned package-lock.json: a version bump needs no hash.
  npmDeps = importNpmLock { npmRoot = src; };
  npmConfigHook = importNpmLock.npmConfigHook;

  meta = {
    description = "MCP server for Uptime Kuma";
    homepage = "https://github.com/DavidFuchs/mcp-uptime-kuma";
    license = lib.licenses.mit;
    mainProgram = "mcp-uptime-kuma";
  };
}

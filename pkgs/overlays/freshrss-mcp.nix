{
  src,
  version,
  lib,
  buildNpmPackage,
  importNpmLock,
}:
# TODO: community MCP — check periodically for an official alternative
buildNpmPackage {
  pname = "freshrss-mcp";
  inherit src version;

  # Deps from the pinned package-lock.json: a version bump needs no hash.
  npmDeps = importNpmLock { npmRoot = src; };
  npmConfigHook = importNpmLock.npmConfigHook;

  meta = {
    description = "MCP server for FreshRSS (Google Reader API)";
    homepage = "https://github.com/ni-c/freshrss-mcp";
    license = lib.licenses.mit;
    mainProgram = "freshrss-mcp";
  };
}

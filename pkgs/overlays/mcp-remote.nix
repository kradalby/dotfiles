{
  src,
  version,
  lib,
  stdenv,
  nodejs_22,
  pnpm_10_latest,
  fetchPnpmDeps,
  pnpmConfigHook,
  makeWrapper,
}:
# TODO: community MCP — check periodically for an official alternative
stdenv.mkDerivation (finalAttrs: {
  pname = "mcp-remote";
  inherit src version;

  pnpmDeps = fetchPnpmDeps {
    inherit (finalAttrs) pname version src;
    pnpm = pnpm_10_latest;
    fetcherVersion = 3;
    hash = "sha256-b/q4RsxsrqLBjcwMCs1Iccu79JpkO3mDN7HZTE96hcw=";
  };

  nativeBuildInputs = [
    nodejs_22
    pnpm_10_latest
    pnpmConfigHook
    makeWrapper
  ];

  buildPhase = ''
    runHook preBuild
    pnpm build
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    rm -rf node_modules
    pnpm install --offline --prod --frozen-lockfile --ignore-scripts
    mkdir -p $out/lib/mcp-remote
    cp -r package.json dist node_modules $out/lib/mcp-remote/
    makeWrapper ${lib.getExe nodejs_22} $out/bin/mcp-remote \
      --add-flags $out/lib/mcp-remote/dist/proxy.js
    runHook postInstall
  '';

  meta = {
    description = "Bridge from stdio MCP clients to remote MCP servers, with OAuth";
    homepage = "https://github.com/geelen/mcp-remote";
    license = lib.licenses.mit;
    mainProgram = "mcp-remote";
  };
})

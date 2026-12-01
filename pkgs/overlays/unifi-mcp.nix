{
  src,
  version,
  lib,
  stdenv,
  nodejs_22,
  pnpm_12,
  fetchPnpmDeps,
  pnpmConfigHook,
  makeWrapper,
}:
# TODO: community MCP — check periodically for an official alternative
stdenv.mkDerivation (finalAttrs: {
  pname = "unifi-mcp";
  inherit src version;

  pnpmDeps = fetchPnpmDeps {
    inherit (finalAttrs) pname version src;
    pnpm = pnpm_12;
    fetcherVersion = 3;
    hash = "sha256-nl1ea1R9747wZbIVji41zXZ3++L94s3Zb4vI/A+Rf28=";
  };

  nativeBuildInputs = [
    nodejs_22
    pnpm_12
    pnpmConfigHook
    makeWrapper
  ];

  buildPhase = ''
    runHook preBuild
    pnpm build
    runHook postBuild
  '';

  # dist/ finds spec/ relative to the package root.
  installPhase = ''
    runHook preInstall

    rm -rf node_modules
    pnpm install --offline --prod --frozen-lockfile --ignore-scripts

    mkdir -p $out/lib/unifi-mcp
    cp -r package.json dist spec node_modules $out/lib/unifi-mcp/
    makeWrapper ${lib.getExe nodejs_22} $out/bin/unifi-mcp \
      --add-flags $out/lib/unifi-mcp/dist/cli.js

    runHook postInstall
  '';

  meta = {
    description = "MCP server for the UniFi Network Integration API";
    homepage = "https://github.com/yo61/unifi-mcp";
    license = lib.licenses.mit;
    mainProgram = "unifi-mcp";
  };
})

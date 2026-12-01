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
stdenv.mkDerivation (finalAttrs: {
  pname = "mcphub";
  inherit src version;

  pnpmDeps = fetchPnpmDeps {
    inherit (finalAttrs) pname version src;
    pnpm = pnpm_10_latest;
    fetcherVersion = 3;
    hash = "sha256-+Sw79+KZTyaE89UFYiHaMy8U++6iBf+XrXqbFrzfPgQ=";
  };

  nativeBuildInputs = [
    nodejs_22
    pnpm_10_latest
    pnpmConfigHook
    makeWrapper
  ];

  # Upstream reads locales from cwd, which must instead be the writable state
  # dir: data/uploads and data/skills land there.
  postPatch = ''
    substituteInPlace src/utils/i18n.ts \
      --replace-fail "process.cwd(), 'locales'" "'$out/lib/mcphub/locales'"
  '';

  buildPhase = ''
    runHook preBuild
    pnpm build
    runHook postBuild
  '';

  # lib/mcphub is the package root: dist/ finds frontend/dist and servers.json
  # by walking up to package.json, so any cwd works.
  installPhase = ''
    runHook preInstall

    rm -rf node_modules
    pnpm install --offline --prod --frozen-lockfile --ignore-scripts

    mkdir -p $out/lib/mcphub/frontend
    cp -r package.json dist locales servers.json node_modules $out/lib/mcphub/
    cp -r frontend/dist $out/lib/mcphub/frontend/

    makeWrapper ${lib.getExe nodejs_22} $out/bin/mcphub \
      --add-flags $out/lib/mcphub/dist/index.js

    runHook postInstall
  '';

  meta = {
    description = "Gateway and control plane for MCP servers";
    homepage = "https://github.com/samanhappy/mcphub";
    license = lib.licenses.asl20;
    mainProgram = "mcphub";
  };
})

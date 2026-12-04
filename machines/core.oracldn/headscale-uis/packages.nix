{ pkgs, inputs }:
let
  inherit (pkgs) lib;
  hashes = builtins.fromJSON (builtins.readFile ./hashes.json);
  hash = name: hashes.${name} or lib.fakeHash;
  source = name: inputs.${name};
  locked = builtins.fromJSON (builtins.readFile ../../../.tack/pins.lock.json);
  version = name: builtins.substring 0 7 locked.${name}.rev;
  npmStatic =
    {
      name,
      patch,
      dist,
      entry,
      extra ? { },
    }:
    pkgs.buildNpmPackage (
      {
        pname = name;
        version = version name;
        src = source name;
        npmDepsHash = hash name;
        nodejs = pkgs.nodejs_24;
        patches = [ patch ];
        installPhase = ''
          runHook preInstall
          mkdir -p "$out/share${entry}"
          cp -r ${dist}/. "$out/share${entry}"
          runHook postInstall
        '';
      }
      // extra
    );
  pnpm = pkgs.pnpm_10;
  pnpmStatic =
    {
      name,
      patch ? null,
      dist,
      entry ? "/",
      workDir ? ".",
      nodejs ? pkgs.nodejs_24,
      packageManager ? pnpm,
      extra ? { },
    }:
    pkgs.stdenvNoCC.mkDerivation (
      finalAttrs:
      {
        pname = "${name}-web";
        version = version name;
        src = source name;
        patches = lib.optional (patch != null) patch;
        nativeBuildInputs = [
          nodejs
          packageManager
          pkgs.pnpmConfigHook
        ];
        pnpmRoot = workDir;
        env.CI = "true";
        pnpmDeps = pkgs.fetchPnpmDeps {
          inherit (finalAttrs)
            pname
            version
            src
            ;
          pnpm = packageManager;
          postUnpack = ''sourceRoot="$sourceRoot/${workDir}"'';
          fetcherVersion = 5;
          hash = hash name;
        };
        buildPhase = ''
          runHook preBuild
          (cd ${workDir} && pnpm run build)
          runHook postBuild
        '';
        installPhase = ''
          runHook preInstall
          mkdir -p "$out/share${entry}"
          cp -r ${workDir}/${dist}/. "$out/share${entry}"
          runHook postInstall
        '';
      }
      // extra
    );
  headplaneSource = source "headplane";
  munmunSrc = source "headscale-munmun";
  munmunBunCache = pkgs.stdenvNoCC.mkDerivation {
    pname = "headscale-munmun-bun-cache";
    version = version "headscale-munmun";
    src = munmunSrc;
    nativeBuildInputs = [ pkgs.bun ];
    buildPhase = ''
      export BUN_INSTALL_CACHE_DIR="$out"
      bun install --frozen-lockfile --ignore-scripts --os linux --cpu '*' --concurrent-scripts 1
    '';
    installPhase = ''
      # Bun's cache index must remain usable after Nix relocates the output.
      while IFS= read -r -d "" link; do
        ln -srfT "$(readlink "$link")" "$link"
      done < <(find "$out" -type l -lname "$out/*" -print0)
    '';
    dontFixup = true;
    outputHashMode = "recursive";
    outputHash = hash "headscale-munmun";
  };
in
{
  headscale-ui = npmStatic {
    name = "headscale-ui";
    patch = ./headscale-ui.patch;
    dist = "build";
    entry = "/web";
  };
  headscale-admin = pnpmStatic {
    name = "headscale-admin";
    patch = ./headscale-admin.patch;
    dist = "build";
    entry = "/admin";
    extra.env.ENDPOINT = "/admin";
  };
  headscale-piying = npmStatic {
    name = "headscale-piying";
    patch = ./headscale-piying.patch;
    dist = "dist";
    entry = "/dashboard";
    extra.preBuild = ''
      export NG_BUILD_MAX_WORKERS=2
      export NG_CLI_ANALYTICS=false
      # CI has no font download access.
      substituteInPlace angular.json --replace-fail '"outputHashing": "all"' '"optimization": {"fonts": false}, "outputHashing": "all"'
    '';
  };
  headscale-munmun = pkgs.stdenvNoCC.mkDerivation {
    pname = "headscale-munmun";
    version = version "headscale-munmun";
    src = munmunSrc;
    patches = [ ./munmun.patch ];
    nativeBuildInputs = [
      pkgs.bun
      pkgs.nodejs_26
    ];
    buildPhase = ''
      runHook preBuild
      export BUN_INSTALL_CACHE_DIR=${munmunBunCache}
      bun install --frozen-lockfile --ignore-scripts --prefer-offline --concurrent-scripts 1
      node node_modules/vite/bin/vite.js build
      runHook postBuild
    '';
    installPhase = ''
      mkdir -p "$out/share"
      cp -r dist/. "$out/share"
    '';
  };
  headplane =
    (pkgs.callPackage (headplaneSource + "/nix/package.nix") {
      headplane-ssh-wasm = null;
    }).overrideAttrs
      (old: {
        patches = (old.patches or [ ]) ++ [ ./headplane.patch ];
        buildPhase = ''
          runHook preBuild
          pnpm build
          runHook postBuild
        '';
        meta.mainProgram = "headplane";
      });
  headcontrol = pkgs.buildGoModule {
    pname = "headcontrol";
    version = version "headcontrol";
    src = source "headcontrol";
    vendorHash = hash "headcontrol";
    patches = [ ./HeadControl.patch ];
    env.CGO_ENABLED = 1;
    postInstall = ''
      mv "$out/bin/headcontrol" "$out/bin/headcontrol-ui"
      mkdir -p "$out/share/headcontrol"
      cp -r templates static "$out/share/headcontrol/"
      cp ${inputs.headcontrol-htmx} "$out/share/headcontrol/static/js/htmx.min.js"
      cp ${inputs.headcontrol-lucide} "$out/share/headcontrol/static/js/lucide.min.js"
    '';
    meta.mainProgram = "headcontrol-ui";
  };
  headscale-panel = pkgs.buildGoModule {
    pname = "headscale-panel";
    version = version "headscale-panel";
    src = source "headscale-panel";
    sourceRoot = "source/backend";
    patches = [ ./panel-backend.patch ];
    vendorHash = hash "headscale-panel-go";
    env.CGO_ENABLED = 1;
    meta.mainProgram = "headscale-panel";
  };
  headscale-panel-frontend = pnpmStatic {
    name = "headscale-panel";
    patch = ./panel-frontend.patch;
    dist = "dist";
    workDir = "frontend";
    nodejs = pkgs.nodejs_26;
    packageManager = pnpm.override { nodejs-slim = pkgs.nodejs-slim_26; };
  };
}

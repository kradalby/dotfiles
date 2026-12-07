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
  bunCache =
    name: src: installArgs:
    pkgs.stdenvNoCC.mkDerivation {
      pname = "${name}-bun-cache";
      version = version name;
      inherit src;
      nativeBuildInputs = [ pkgs.bun ];
      buildPhase = ''
        export BUN_INSTALL_CACHE_DIR="$out"
        bun install --frozen-lockfile --ignore-scripts --os linux --cpu '*' --concurrent-scripts 1 ${installArgs}
      '';
      installPhase = ''
        # Bun's cache index must remain usable after Nix relocates the output.
        while IFS= read -r -d "" link; do
          ln -srfT "$(readlink "$link")" "$link"
        done < <(find "$out" -type l -lname "$out/*" -print0)
      '';
      dontFixup = true;
      outputHashMode = "recursive";
      outputHash = hash name;
    };
  bunStatic =
    name: src:
    pkgs.stdenvNoCC.mkDerivation {
      pname = name;
      version = version name;
      inherit src;
      nativeBuildInputs = [
        pkgs.bun
        pkgs.nodejs_26
      ];
      buildPhase = ''
        runHook preBuild
        export BUN_INSTALL_CACHE_DIR=${bunCache name src ""}
        bun install --frozen-lockfile --ignore-scripts --prefer-offline --concurrent-scripts 1
        patchShebangs node_modules/vite/bin/vite.js
        bun run build
        runHook postBuild
      '';
      installPhase = ''
        mkdir -p "$out/share"
        cp -r dist/. "$out/share"
      '';
    };
in
{
  headscale-ui = pkgs.runCommand "headscale-ui-${locked.headscale-ui.version}" { } ''
    mkdir -p "$out/share"
    ${pkgs.unzip}/bin/unzip -q ${inputs.headscale-ui} -d "$out/share"
  '';
  headscale-admin = pkgs.runCommand "headscale-admin-${locked.headscale-admin.version}" { } ''
    mkdir -p "$out/share/admin"
    tar -xf ${inputs.headscale-admin} -C "$out/share/admin"
  '';
  headscale-piying = npmStatic {
    name = "headscale-piying";
    dist = "dist";
    entry = "/dashboard";
    extra.preBuild = ''
      export NG_BUILD_MAX_WORKERS=2
      export NG_CLI_ANALYTICS=false
      # CI has no font download access.
      ./node_modules/.bin/ng config projects.headscale-piying.architect.build.configurations.production.optimization.fonts.inline false
    '';
  };
  headscale-munmun = bunStatic "headscale-munmun" (source "headscale-munmun");
  headplane =
    (pkgs.callPackage (headplaneSource + "/nix/package.nix") {
      headplane-ssh-wasm = pkgs.callPackage (headplaneSource + "/nix/ssh-wasm.nix") {
        buildGoModule = pkgs.buildGoModule.override { go = pkgs.go_1_27; };
        go = pkgs.go_1_27;
      };
    }).overrideAttrs
      { meta.mainProgram = "headplane"; };
  headcontrol = pkgs.buildGoModule {
    pname = "headcontrol";
    version = version "headcontrol";
    src = source "headcontrol";
    vendorHash = hash "headcontrol";
    env.CGO_ENABLED = 1;
    postInstall = ''
      mv "$out/bin/headcontrol" "$out/bin/headcontrol-ui"
      mkdir -p "$out/share/headcontrol"
      cp -r templates static "$out/share/headcontrol/"
    '';
    meta.mainProgram = "headcontrol-ui";
  };
  headscale-panel = pkgs.buildGoModule {
    pname = "headscale-panel";
    version = version "headscale-panel";
    src = source "headscale-panel";
    sourceRoot = "source/backend";
    vendorHash = hash "headscale-panel-go";
    env.CGO_ENABLED = 1;
    meta.mainProgram = "headscale-panel";
  };
  headscale-panel-frontend = pnpmStatic {
    name = "headscale-panel";
    dist = "dist";
    workDir = "frontend";
    nodejs = pkgs.nodejs_26;
    packageManager = pnpm.override { nodejs-slim = pkgs.nodejs-slim_26; };
  };
  headscale-web = pkgs.runCommand "headscale-web-${locked.headscale-web.version}" { } ''
    mkdir -p "$out/share"
    tar -xf ${inputs.headscale-web} -C "$out/share"
  '';
  headscale-webui = npmStatic {
    name = "headscale-webui";
    dist = "dist";
    entry = "/";
    extra.npmBuildScript = "build:prod";
  };
  headscale-yoofi-frontend = bunStatic "headscale-yoofi" "${source "headscale-yoofi"}/frontend";
  headscale-yoofi = pkgs.buildGoModule {
    pname = "headscale-yoofi";
    version = version "headscale-yoofi";
    src = source "headscale-yoofi";
    sourceRoot = "source/backend";
    subPackages = [ "cmd/server" ];
    vendorHash = hash "headscale-yoofi-go";
    env.CGO_ENABLED = 1;
    postInstall = ''
      mv "$out/bin/server" "$out/bin/headscale-yoofi"
    '';
    meta.mainProgram = "headscale-yoofi";
  };
  panescale = pkgs.stdenvNoCC.mkDerivation {
    pname = "panescale";
    version = version "panescale";
    src = source "panescale";
    patches = [ ./panescale-node-fields.patch ];
    nativeBuildInputs = [
      pkgs.bun
      pkgs.makeWrapper
    ];
    buildPhase = ''
      runHook preBuild
      export BUN_INSTALL_CACHE_DIR=${bunCache "panescale" (source "panescale") "--filter panescale"}
      bun install --filter panescale --frozen-lockfile --ignore-scripts --prefer-offline --concurrent-scripts 1
      (cd apps/panescale && bun run build)
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      mkdir -p "$out/share"
      cp -r apps/panescale/build/. "$out/share"
      makeWrapper ${lib.getExe pkgs.bun} "$out/bin/panescale" \
        --add-flags "--bun $out/share/index.js"
      runHook postInstall
    '';
    meta.mainProgram = "panescale";
  };
}

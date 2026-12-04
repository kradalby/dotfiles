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
    {
      name,
      patch,
      src ? source name,
    }:
    pkgs.stdenvNoCC.mkDerivation {
      pname = name;
      version = version name;
      inherit src;
      patches = [ patch ];
      nativeBuildInputs = [
        pkgs.bun
        pkgs.nodejs_26
      ];
      buildPhase = ''
        runHook preBuild
        export BUN_INSTALL_CACHE_DIR=${bunCache name src ""}
        bun install --frozen-lockfile --ignore-scripts --prefer-offline --concurrent-scripts 1
        node node_modules/vite/bin/vite.js build
        runHook postBuild
      '';
      installPhase = ''
        mkdir -p "$out/share"
        cp -r dist/. "$out/share"
      '';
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
  headscale-munmun = bunStatic {
    name = "headscale-munmun";
    patch = ./munmun.patch;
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
  headscale-web = pkgs.runCommand "headscale-web-${locked.headscale-web.version}" { } ''
    mkdir -p "$out/share"
    tar -xf ${inputs.headscale-web} -C "$out/share"
    cp ${./headscale-web-session.js} "$out/share/fleet-session.js"
    substituteInPlace "$out/share/index.html" \
      --replace-fail '</head>' '<script src="/fleet-session.js"></script></head>'
  '';
  headscale-webui = npmStatic {
    name = "headscale-webui";
    patch = ./headscale-webui.patch;
    dist = "dist";
    entry = "/";
    extra = {
      npmBuildScript = "build:prod";
      preBuild = ''
        # The gateway permits same-origin assets. Use icons from the pinned npm set.
        ${lib.getExe pkgs.jq} -e '
          [
            {prefix, width, height, icons: (.icons | {"arrow-right-up", "close-wifi", ghost, home})},
            {prefix: "carbon", width, height, icons: (.icons | {
              "add-large": .plus,
              "api-key": .key,
              "deploy": .rocket,
              "overflow-menu-horizontal": .more,
              "password": .lock,
              "radio-button-checked": ."radio-one",
              "user-avatar-filled": .user,
              "vpn-policy": .protect,
              "warning": .attention
            })}
          ] | if any(.[].icons[]; . == null) then error("missing bundled icon") else . end
        ' node_modules/@iconify-json/icon-park-outline/icons.json > src/assets/fleet-icons.json
      '';
      postInstall = ''
        mkdir -p "$out/share/monaco"
        cp -r node_modules/monaco-editor/min/vs "$out/share/monaco/"
      '';
    };
  };
  headscale-yoofi = bunStatic {
    name = "headscale-yoofi";
    patch = ./headscale-yoofi.patch;
    src = "${source "headscale-yoofi"}/frontend";
  };
  panescale = pkgs.stdenvNoCC.mkDerivation {
    pname = "panescale";
    version = version "panescale";
    src = source "panescale";
    patches = [ ./panescale.patch ];
    nativeBuildInputs = [
      pkgs.bun
      pkgs.makeWrapper
    ];
    buildPhase = ''
      runHook preBuild
      export BUN_INSTALL_CACHE_DIR=${bunCache "panescale" (source "panescale") "--filter panescale"}
      bun install --filter panescale --frozen-lockfile --ignore-scripts --prefer-offline --concurrent-scripts 1
      (cd apps/panescale && bun run build)
      # Bun rejects adapter-node's hostname when listening on a Unix socket.
      substituteInPlace apps/panescale/build/index.js \
        --replace-fail 'server.listen({ path, host, port },' 'server.listen(path ? { path } : { host, port },'
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      mkdir -p "$out/share"
      cp -r apps/panescale/build/. "$out/share"
      makeWrapper ${lib.getExe pkgs.bun} "$out/bin/panescale" \
        --add-flags "$out/share/index.js" \
        --set HEADSCALE_URL http://localhost \
        --set HEADSCALE_API_KEY tailnet-managed
      runHook postInstall
    '';
    meta.mainProgram = "panescale";
  };
}

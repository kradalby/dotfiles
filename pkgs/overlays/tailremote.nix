{
  src,
  version,
  lib,
  stdenv,
  cairo,
  cmake,
  coreutils,
  curl,
  glib,
  libei,
  libgbm,
  libxkbcommon,
  makeBinaryWrapper,
  ninja,
  nodejs,
  openssl,
  pango,
  pipewire,
  pkg-config,
  python3,
  systemdLibs,
  wayland,
  wayland-protocols,
  wayland-scanner,
  wl-clipboard,
  writableTmpDirAsHomeHook,
  x264,
}:
# Adapted from 9bingyin/nur-packages (MIT, see NOTICE).
stdenv.mkDerivation {
  pname = "tailremote";
  inherit src version;

  strictDeps = true;

  nativeBuildInputs = [
    cmake
    makeBinaryWrapper
    ninja
    nodejs
    pkg-config
    python3
    wayland-scanner
  ];

  buildInputs = [
    libei
    openssl
    pipewire
    systemdLibs
    wayland
    wayland-protocols
  ];

  cmakeDir = "../linux";

  # Upstream forces LTO; plain ar drops the symbol index its archives need.
  cmakeFlags = [
    (lib.cmakeFeature "TAILREMOTE_VERSION" version)
    (lib.cmakeFeature "CMAKE_AR" "${stdenv.cc.cc}/bin/gcc-ar")
    (lib.cmakeFeature "CMAKE_RANLIB" "${stdenv.cc.cc}/bin/gcc-ranlib")
    (lib.cmakeFeature "CMAKE_NM" "${stdenv.cc.cc}/bin/gcc-nm")
  ];

  # Upstream trusts only a root-owned tailscale at a fixed path, and rejects
  # group-writable parents; the store itself is 1775. The test edits stand in
  # for /usr/bin, /tmp and multicast, which the sandbox lacks.
  postPatch = ''
    substituteInPlace linux/src/main.c \
      --replace-fail /usr/share/tailremote/web "$out/share/tailremote/web"
    substituteInPlace linux/src/tr_tailscale.c \
      --replace-fail /usr/bin/tailscale /run/current-system/sw/bin/tailscale \
      --replace-fail '|| (st.st_mode & 0022) != 0) {' \
        '|| ((st.st_mode & 0022) != 0 && !(strcmp(dir, "${builtins.storeDir}") == 0 && (st.st_mode & 07777) == 01775))) {'
    substituteInPlace linux/tests/test_wol.c \
      --replace-fail /tmp/tr_test_wol_cache_ /tmp/tr_test_wol/cache_
    substituteInPlace linux/tests/test_proc.c \
      --replace-fail 'char path_env[256];' 'char path_env[1024];' \
      --replace-fail 'char path_env[384];' 'char path_env[1024];' \
      --replace-fail /usr/bin:/bin "${coreutils}/bin:/bin"
    substituteInPlace linux/tests/test_update_check.c \
      --replace-fail \
        'const char *curl_real = access("/usr/bin/curl", X_OK) == 0 ? "/usr/bin/curl" : "/bin/curl";' \
        'const char *curl_real = "${lib.getExe curl}";'
    substituteInPlace linux/tests/test_mdns.c \
      --replace-fail '    CHECK(mdns != NULL);' \
        '    if (mdns == NULL) { printf("[skip] multicast unavailable\n"); return 0; }'
  '';

  nativeCheckInputs = [ writableTmpDirAsHomeHook ];
  doCheck = true;
  # The software encoder is loaded with dlopen; hosts without a GPU depend on it.
  preCheck = "export LD_LIBRARY_PATH=${lib.makeLibraryPath [ x264 ]}";

  installPhase = ''
    runHook preInstall
    install -Dm755 tailremote "$out/bin/tailremote"
    mkdir -p "$out/share/tailremote"
    cp -r --no-preserve=mode ../web "$out/share/tailremote/web"
    python3 ../scripts/minify-web.py "$out/share/tailremote/web"
    runHook postInstall
  '';

  # All of these are loaded with dlopen.
  postFixup = ''
    wrapProgram "$out/bin/tailremote" \
      --prefix LD_LIBRARY_PATH : ${
        lib.makeLibraryPath [
          cairo
          curl
          glib
          libgbm
          libxkbcommon
          pango
          wayland
          x264
        ]
      } \
      --suffix PATH : ${
        lib.makeBinPath [
          curl
          wl-clipboard
        ]
      }
  '';

  meta = {
    description = "Remote desktop host for Wayland, viewed in a browser over Tailscale";
    homepage = "https://github.com/LewisOrton/tailremote";
    changelog = "https://github.com/LewisOrton/tailremote/releases/tag/v${version}";
    license = lib.licenses.agpl3Only;
    mainProgram = "tailremote";
    platforms = lib.platforms.linux;
  };
}

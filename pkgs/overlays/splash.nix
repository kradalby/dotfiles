{
  src,
  version,
  lib,
  stdenvNoCC,
}:
stdenvNoCC.mkDerivation {
  pname = "splash";
  inherit src version;

  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;
  # Preserve upstream signatures and relative library paths.
  dontFixup = true;

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/bin" "$out/libexec/splash"
    cp -R "$src/." "$out/libexec/splash/"
    cat > "$out/bin/splash" <<EOF
    #!/bin/sh
    export PYTHONDONTWRITEBYTECODE=1
    exec "$out/libexec/splash/python/bin/python3" -s -u "$out/libexec/splash/install/launcher.py" "\$@"
    EOF
    chmod +x "$out/bin/splash"
    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    test -x "$out/libexec/splash/engine/splash"
    test -s "$out/libexec/splash/engine/splash.metallib"
    test -s "$out/libexec/splash/engine/host-step.metallib"
    test "$("$out/bin/splash" --version)" = "Splash $version"
    runHook postInstallCheck
  '';

  meta = {
    description = "Local inference engine for Apple silicon";
    homepage = "https://github.com/incoai/splash";
    license = lib.licenses.asl20;
    mainProgram = "splash";
    platforms = [ "aarch64-darwin" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}

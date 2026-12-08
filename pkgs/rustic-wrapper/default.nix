{
  lib,
  buildGoModule,
}:
buildGoModule {
  pname = "rustic-wrapper";
  version = "0.1.0";

  src = ./.;

  vendorHash = "sha256-PYlVIdYlLNYbdn+xVADZ+hu9bFui0GVdA1aZvuF6Pgk=";

  env.CGO_ENABLED = 0;

  meta = {
    description = "Compiled Mach-O wrapper for RusticBackup.app FDA grant on macOS";
    license = lib.licenses.eupl12;
    mainProgram = "rustic-wrapper";
  };
}

{
  src,
  version,
  stalwart_1,
}:
# nixpkgs' derivation on our source pin. A store locks to `enterprise` on or
# off at its first start; without a licence key the server runs as the
# community edition.
(stalwart_1.override { stalwartEnterprise = true; }).overrideAttrs (old: {
  inherit src version;
  cargoHash = "sha256-oB0a2PwZ/IAqTpufvgXq+LwufT9enZt/QcYQ3OvcZs8=";

  # Upstream's Cargo defaults replace the recipe's list, which adds backends we never run.
  cargoBuildNoDefaultFeatures = false;
  cargoBuildFeatures = [ ];

  # Upstream links the release in one fat-LTO unit, a single process needing
  # most of a builder's memory. Thin LTO keeps cross-crate inlining and builds
  # on shared machines.
  env = old.env // {
    CARGO_PROFILE_RELEASE_LTO = "thin";
    CARGO_PROFILE_RELEASE_CODEGEN_UNITS = "16";
  };

  meta = old.meta // {
    platforms = [ "x86_64-linux" ];
  };
})

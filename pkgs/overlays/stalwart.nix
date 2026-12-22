{
  src,
  version,
  lib,
  stalwart_1,
}:
# nixpkgs' derivation on our source pin. The release binaries carry the
# enterprise feature set and a store locks to the edition that first opened
# it, so this builds the community edition, and only the RocksDB store: every
# other backend is code we would ship and never run.
stalwart_1.overrideAttrs (old: {
  inherit src version;
  cargoHash = "sha256-oB0a2PwZ/IAqTpufvgXq+LwufT9enZt/QcYQ3OvcZs8=";

  # buildRustPackage derives the cargo* lists from its arguments, not from
  # the final attrs, so an override must set them itself.
  buildFeatures = [ "rocks" ];
  cargoBuildFeatures = [ "rocks" ];
  cargoCheckFeatures = [ "rocks" ];

  # Upstream links the release in one fat-LTO unit, a single process needing
  # most of a builder's memory. Thin LTO keeps cross-crate inlining and builds
  # on shared machines.
  env = old.env // {
    CARGO_PROFILE_RELEASE_LTO = "thin";
    CARGO_PROFILE_RELEASE_CODEGEN_UNITS = "16";
  };

  meta = old.meta // {
    license = [ lib.licenses.agpl3Only ];
    platforms = [ "x86_64-linux" ];
  };
})

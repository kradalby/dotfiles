{
  src,
  version,
  stalwart_1,
}:
# nixpkgs' derivation on our source pin, with upstream's release features minus
# the backends we never run. A store locks to `enterprise` on or off at its
# first start; without a licence key the server runs as the community edition.
(stalwart_1.override { stalwartEnterprise = true; }).overrideAttrs (
  old:
  let
    features = [
      "rocks"
      "exchange"
      "enterprise"
    ];
  in
  {
    inherit src version;
    cargoHash = "sha256-oB0a2PwZ/IAqTpufvgXq+LwufT9enZt/QcYQ3OvcZs8=";

    # buildRustPackage derives the cargo* lists from its arguments, not from
    # the final attrs, so an override must set them itself.
    buildFeatures = features;
    cargoBuildFeatures = features;
    cargoCheckFeatures = features;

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
  }
)

{
  src,
  version,
  gotools,
}:
# x/tools must keep up with the Go release: nixpkgs' 0.44 predates the fleet's
# Go, and its go/packages loads no types there, breaking stringer and bundle.
gotools.overrideAttrs (
  _: _: {
    inherit src version;

    vendorHash = "sha256-J0I8WVEqAVUxuDObAwu/dGxdc0/sBKIB06+jStEHHbo=";
  }
)

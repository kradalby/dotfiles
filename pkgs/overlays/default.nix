{ inputs }:
let
  # A tack pin's source and version: tag pins carry their tag, branch pins the
  # short rev.
  pin =
    name:
    let
      m = inputs._meta.${name};
    in
    {
      src = inputs.${name};
      version =
        if m.tag or null != null then
          builtins.head (builtins.match "v?(.*)" m.tag)
        else
          builtins.substring 0 7 m.rev;
    };
in
final: prev:
let
  # Our Go: the `go` pin, built by kranix. Only our packages and dev tools use
  # it; nixpkgs' packages keep the channel Go and Hydra's cache.
  tc = inputs.kranix.lib.goToolchain prev inputs.go;
  callGo =
    path: args:
    prev.lib.callPackageWith (
      final
      // {
        inherit (tc) go buildGoModule;
        # kranix helpers, e.g. prometheusRules for rules a package ships.
        kn = inputs.kranix.lib;
      }
    ) path args;
in
{
  goPinned = tc.go;
  buildGoPinnedModule = tc.buildGoModule;

  # Built on plain nixpkgs-unstable, as the standalone flake was.
  neovim-kradalby =
    inputs.nixpkgs-unstable.legacyPackages.${prev.stdenv.hostPlatform.system}.callPackage ../neovim
      {
        plugins = builtins.mapAttrs (name: _: pin name) (
          prev.lib.filterAttrs (_: m: m.group or null == "nvim-plugins") inputs._meta
        );
      };

  tailscale-tools = callGo ./tailscale-tools.nix (pin "tailscale-tools");

  setec = callGo ./setec.nix (pin "setec");

  squibble = callGo ./squibble.nix (pin "squibble");

  eb = prev.callPackage ./eb.nix (pin "eb");

  cook-cli = prev.callPackage ./cook.nix (pin "cook-cli");

  cook-mcp = prev.callPackage ./cook-mcp.nix (pin "cook-mcp");

  mcp-picnic = prev.callPackage ./mcp-picnic.nix (pin "mcp-picnic");

  mcphub = prev.callPackage ./mcphub.nix (pin "mcphub");

  mcp-remote = prev.callPackage ./mcp-remote.nix (pin "mcp-remote");

  github-mcp-server = callGo ./github-mcp-server.nix (pin "github-mcp-server");

  mcp-uptime-kuma = prev.callPackage ./mcp-uptime-kuma.nix (pin "mcp-uptime-kuma");

  freshrss-mcp = prev.callPackage ./freshrss-mcp.nix (pin "freshrss-mcp");

  tailscale-mcp = prev.callPackage ./tailscale-mcp.nix (pin "tailscale-mcp");

  unifi-mcp = prev.callPackage ./unifi-mcp.nix (pin "unifi-mcp");

  comet-kvm = prev.callPackage ./comet-kvm.nix (pin "comet-kvm");

  authkey = callGo ./authkey { };

  rnb = callGo ./rnb { };

  rustic-wrapper = callGo ../rustic-wrapper { };

  p3-controller = callGo ../p3-controller { };

  ac-web = callGo ../ac-web { };

  oci-usage-exporter = callGo ../oci-usage-exporter { };

  github-star-feed = callGo ../github-star-feed { };

  energyd = callGo ../energyd { };

  dashboards = callGo ../dashboards { };

  pm-cli = callGo ./pm-cli.nix (pin "pm-cli");

  herald = prev.callPackage ./herald.nix (pin "herald");

  # Mail server and its provisioning CLI, selected explicitly by
  # machines/mail.giga/stalwart.nix. Own names, and recipes from the module's
  # nixpkgs pin: a fleet bump moves only the toolchain under them, never the
  # mail versions, and stock `stalwart` stays stock.
  stalwart-mail = prev.callPackage ./stalwart.nix (
    pin "stalwart"
    // {
      stalwart_1 =
        prev.callPackage "${inputs.nixpkgs-stalwart-module}/pkgs/by-name/st/stalwart_1/package.nix"
          { };
    }
  );
  stalwart-mail-cli =
    prev.callPackage "${inputs.nixpkgs-stalwart-module}/pkgs/by-name/st/stalwart-cli/package.nix"
      { };

  # home/fish.nix plugins; home-manager modules see pkgs, not inputs.
  fish-plugin-srcs = {
    nix-env = inputs.fish-nix-env;
    abbr-tips = inputs.fish-abbr-tips;
  };

  gotools = prev.callPackage ./gotools.nix ({ gotools = tc.withGo prev.gotools; } // pin "gotools");
  gopls = tc.withGo prev.gopls;
  delve = tc.withGo prev.delve;
  golangci-lint = tc.withGo prev.golangci-lint;
  go-tools = tc.withGo prev.go-tools;
  gofumpt = tc.withGo prev.gofumpt;
  golines = tc.withGo prev.golines;
  gotestsum = tc.withGo prev.gotestsum;
}
// prev.lib.optionalAttrs (prev.stdenv.hostPlatform.system == "aarch64-darwin") {
  splash = prev.callPackage ./splash.nix (pin "splash");
}

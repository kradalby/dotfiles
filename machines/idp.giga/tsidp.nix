# tsidp and its state: the key that signs logins, the registered clients, and
# the tailnet node `idp`. Losing it changes all three.
{ config, lib, ... }:
let
  dataset = "rpool/data/tsidp";
  # The module's DynamicUser makes /var/lib/tsidp a link to this.
  state = "/var/lib/private/tsidp";
in
{
  imports = [ ../../common/sanoid-exporter.nix ];

  # The flake's module, not the one in nixpkgs.
  disabledModules = [ "services/security/tsidp.nix" ];

  config = lib.mkMerge [
    {
      # Off until the state is here: two nodes with one identity fight over it.
      services.tsidp.enable = false;

      # Made by hand (README.md). nofail: the host boots without it.
      fileSystems.${state} = {
        device = dataset;
        fsType = "zfs";
        options = [
          "zfsutil"
          "nofail"
        ];
      };
      # The mount creates the parent, open to all users.
      systemd.tmpfiles.rules = [ "d /var/lib/private 0700 root root -" ];
    }

    (lib.mkIf config.services.tsidp.enable {
      # Without its state it would start as a new node with a new key. An
      # assertion, not a condition: that would skip it in silence.
      systemd.services.tsidp.unitConfig = {
        RequiresMountsFor = [ state ];
        AssertPathExists = "${state}/tailscaled.state";
      };

      services.sanoid = {
        enable = true;
        datasets.${dataset} = {
          autosnap = true;
          autoprune = true;
          hourly = 24;
          daily = 7;
          monthly = 0;
          yearly = 0;
        };
      };

      # Only through tsrestic on storage.giga, which refuses to delete: it prunes
      # by its own rules when this host asks. The other servers have no login.
      # Opaque repo name: nothing host-identifying at the provider.
      services.restic.jobs.jotta = {
        enable = true;
        site = "jotta";
        secret = "restic-idp-giga-token";
        repository = "rest:http://restic-giga.dalby.ts.net/jotta/cc44c86d61eb4ef19cbc1ce08a754744/";
        snapshots.${dataset} = [
          "oidc-key.json"
          "tailscaled.state"
        ];
        pruneOpts = [ ];
        serverPrune = true;
        # Jotta egress is paid/slow: metadata only, monthly.
        check = {
          args = [ ];
          interval = "monthly";
        };
      };
    })
  ];
}

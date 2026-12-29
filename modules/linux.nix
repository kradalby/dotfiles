{
  imports = [
    ./inference
    ./inference/linux.nix
    ./mqtt-exporter
    ./oci-usage-exporter.nix
    ./github-star-feed.nix
    ./mcphub.nix
    ./mcp-gate.nix
    ./energyd.nix
    ./tailscale-proxy.nix
    ./vhost.nix
    ./restic-jobs.nix
    ./restic-jobs-linux.nix
    ./setec-secrets.nix
    ./zfs-setec.nix
    ./sqlite-backup

    ./cook-server.nix
    ./syncthing-nixos.nix
  ];
}

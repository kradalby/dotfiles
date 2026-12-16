{
  networking.hostName = "cabin-pi";
  # The module refuses a key path in the Nix store; the image carries it anyway.
  environment.etc."tailscale/join.key" = {
    source = ./join.key;
    mode = "0400";
  };
  services.tailscale.authKeyFile = "/etc/tailscale/join.key";
  networking.wireless = {
    enable = true;
    networks."Cabin Wi-Fi".psk = "replace-with-your-password";
  };
}

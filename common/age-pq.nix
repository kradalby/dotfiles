{ config, lib, ... }:
# Lets agenix decrypt with the host's post-quantum key. The SSH keys stay until
# every secret is re-encrypted to PQ recipients.
{
  imports = [ ./age-pq-key.nix ];

  age.identityPaths = [
    "/etc/age/host-pq.key"
  ]
  ++ map (e: e.path) (
    lib.filter (e: e.type == "rsa" || e.type == "ed25519") config.services.openssh.hostKeys
  );
}

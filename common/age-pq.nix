{
  config,
  lib,
  pkgs,
  ...
}:
# A post-quantum age identity per host. SSH host keys can only be classic
# (X25519) recipients, and age will not mix those with PQ ones in one file, so
# a PQ-encrypted secret needs a dedicated key. Made on first activation, like
# SSH host keys, and the public half is written beside it for `age-update-key` to collect.
let
  key = "/etc/age/host-pq.key";
  pub = "/etc/age/host-pq.pub";
in
{
  system.activationScripts.agePqKey = {
    deps = [ "specialfs" ];
    text = ''
      if [ ! -s ${key} ]; then
        (umask 077; mkdir -p ${dirOf key}; ${pkgs.age}/bin/age-keygen -pq -o ${key})
      fi
      ${pkgs.age}/bin/age-keygen -y ${key} >${pub}
    '';
  };
  # The key has to exist before agenix tries to decrypt with it. agenix only
  # defines this script when it has secrets and sysusers is off (otherwise it
  # is a unit that starts after activation).
  system.activationScripts.agenixInstall = lib.mkIf (
    config.age.enable && !config.systemd.sysusers.enable && !config.services.userborn.enable
  ) { deps = [ "agePqKey" ]; };

  # The SSH keys stay until every secret is re-encrypted to PQ recipients.
  age.identityPaths = [
    key
  ]
  ++ map (e: e.path) (
    lib.filter (e: e.type == "rsa" || e.type == "ed25519") config.services.openssh.hostKeys
  );
}

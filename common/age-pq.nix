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
  # The public half doubles as the record that this host has an identity. If only
  # the key is gone, a silent replacement would orphan every secret encrypted to
  # it, so fail the activation instead.
  system.activationScripts.agePqKey = {
    deps = [ "specialfs" ];
    text = ''
      if [ ! -s ${key} ] && [ -s ${pub} ]; then
        echo "${key} is lost: restore it, or remove ${pub} to get a new identity and rekey" >&2
        false
      else
        mkdir -p ${dirOf key}
        if [ ! -s ${key} ]; then
          (
            umask 077
            rm -f ${key}.tmp
            ${pkgs.age}/bin/age-keygen -pq -o ${key}.tmp && sync ${key}.tmp && mv -f ${key}.tmp ${key}
          )
        fi
        if [ ! -s ${pub} ]; then
          ${pkgs.age}/bin/age-keygen -y ${key} >${pub}.tmp && mv -f ${pub}.tmp ${pub}
        fi
      fi
    '';
  };

  # The SSH keys stay until every secret is re-encrypted to PQ recipients.
  age.identityPaths = [
    key
  ]
  ++ map (e: e.path) (
    lib.filter (e: e.type == "rsa" || e.type == "ed25519") config.services.openssh.hostKeys
  );
}

# gigabuilder

Bare metal at Gigahost: binary cache, Nix builder, mail relay, and the Incus
host of [`garnix`](../garnix).

## SSH without the tailnet

The WAN takes SSH over IPv4 only, from the source addresses in
[`networking.nix`](networking.nix). Anywhere else it times out. A new address at
one of those sites closes the way in from there: deploy the new one while the
tailnet still works.

## Break-glass to core.giga

IncusOS has no SSH. When its Tailscale is down, its Incus API answers on the public
address to gigabuilder alone, so tunnel through here. This host only forwards: it
holds no client certificate, the Mac does.

1. On krair, from one of those sites:

   ```sh
   ssh -N -o HostKeyAlias=gigabuilder \
     -L 18443:core.giga.fap.no:8443 root@194.32.107.146
   ```

2. In a second shell, print the fingerprint the Mac already trusts. Add the
   remote only if it shows the same one, or gigabuilder is answering itself:

   ```sh
   openssl x509 -in ~/.config/incus/servercerts/core-giga.crt -noout \
     -fingerprint -sha256 | tr -d : | tr A-F a-f
   incus remote add core-giga-wan https://127.0.0.1:18443
   incus list core-giga-wan:
   ```

3. Afterwards: `incus remote remove core-giga-wan`.

To test it, stop Tailscale on the Mac first. If Incus itself is down, the same tunnel
to port 8444 reaches the fallback listener. The allowlist is `admin_allowlist` in
the infrastructure repo, `incus/giga_model/main.tf`.

# Approvals for temporary access. Off until its secrets exist (README.md).
{ config, lib, ... }:
let
  tskey = ../../secrets/tsjit-tskey.age;
  tailscale = ../../secrets/tsjit-tailscale.age;
  discord = ../../secrets/tsjit-discord.age;
in
lib.mkIf
  (lib.all builtins.pathExists [
    tskey
    tailscale
    discord
  ])
  {
    age.secrets.tsjit-tskey.file = tskey;
    age.secrets.tsjit-tailscale.file = tailscale;
    age.secrets.tsjit-discord.file = discord;

    services.tsjit = {
      enable = true;
      baseUrl = "https://tsjit.dalby.ts.net";
      # TODO(kradalby): tailscaleClientId, once the OAuth client exists. Without
      # it the build fails.
      authKeyFile = config.age.secrets.tsjit-tskey.path;
      tailscaleClientSecretFile = config.age.secrets.tsjit-tailscale.path;
      discordWebhookFile = config.age.secrets.tsjit-discord.path;
    };

    # The path of a secret never changes, so a new one would not restart it.
    systemd.services.tsjit.restartTriggers = [
      tailscale
      discord
    ];
  }

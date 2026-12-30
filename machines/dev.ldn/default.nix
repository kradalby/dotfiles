{
  config,
  lib,
  ...
}:
{
  imports = [
    ../../profiles/dev
    ../../common/incus-vm-ldn.nix
  ];

  networking = {
    hostName = "dev";
    interfaces."${config.my.lan}" = {
      useDHCP = false;
      ipv4.addresses = [
        {
          address = "10.65.0.27";
          prefixLength = 24;
        }
      ];
      ipv4.routes = [
        {
          address = "10.65.0.1";
          prefixLength = 32;
        }
      ];
    };
  };

  # Static addressing only: take no IPv6 config from router advertisements.
  boot.kernel.sysctl = {
    "net.ipv6.conf.all.accept_ra" = 0;
    "net.ipv6.conf.all.autoconf" = 0;
    "net.ipv6.conf.all.use_tempaddr" = 0;
  };

  services.tailscale = {
    # 192.168.156.0/24 = the IoT VLAN (unifi vlan 156); routed here so
    # core.oracldn's tasmota/homewizard exporters can reach *.ldn devices.
    # Needs the unifi LAN->IoT firewall to permit the probe.
    advertiseRoutes = [
      "10.65.0.0/16"
      "192.168.156.0/24"
      "2a02:6b66:7019::/64"
    ];
  };

  # Agents here ask a person before they enter a locked host. Direct, not through
  # the hub: tsjit must see the device that asks.
  home-manager.users.kradalby.my.mcp.extraServers.tsjit.url = "https://tsjit.dalby.ts.net:8443/mcp";

  # Keeps Remote Control and the claude.ai connectors.
  swapDevices = lib.mkForce [
    {
      device = "/swapfile";
      size = 8192;
    }
  ];

  nix.settings = {
    # Above the fleet default: many concurrent agent builds can consume the
    # gap between the two thresholds faster than the daemon collects, and a
    # collection that fires mid-build fails it ("failed to obtain
    # derivation"), so both must clear a full closure rebuild. Sized for this
    # host's disk.
    min-free = 30 * 1024 * 1024 * 1024;
    max-free = 100 * 1024 * 1024 * 1024;
  };

  my.dev.claudeLogin = true;
  my.dev.ownSigningKey = true;

  # Offsite repo name on Jotta — house convention, nothing host-identifying
  # on the provider side.
  services.restic.jobs.jotta.targetHost = "24265df668ee1063b968320aa77677cf";

  services.syncthings.personal.settings.folders."cooklang-recipes" = {
    id = "cooklang-recipes";
    path = "/home/kradalby/cooklang";
    devices = [ "dev.oracfurt-cooklang" ];
    type = "sendreceive";
  };

  home-manager.users.kradalby = {
    my.cooklang.recipes = "/home/kradalby/cooklang";
    # This is the box the fleet is deployed from, so it is the one that wants
    # standing role agents. Each is briefed from that repo's own
    # .agents/skills/<role>/SKILL.md, so the rules live with the thing they
    # act on.
    my.ac.permagents = [
      {
        repo = "dotfiles";
        role = "deploy";
      }
      {
        repo = "dotfiles";
        role = "triage";
        model = "sonnet";
      }
      {
        repo = "sfiber";
        role = "deploy";
      }
      {
        repo = "sfiber";
        role = "triage";
        model = "sonnet";
      }
      # Upstream repo: briefs live in rc/claude/commands/headscale-<role>.md.
      {
        repo = "headscale";
        role = "boss";
      }
      {
        repo = "headscale";
        role = "triage";
        # Watching and routing, not deep work: the research tabs it opens do that.
        model = "sonnet";
      }
    ];

    # infrastructure has no deploy role — tofu is applied by hand, per module —
    # but it is worked on continuously, so keep its main agent standing, beside
    # the dotfiles agents.
    my.ac.mainSessions = [
      {
        repo = "infrastructure";
        session = "dotfiles";
        tab = "infra";
      }
    ];
  };

  # This value determines the NixOS release from which the default
  # settings for stateful data, like file locations and database versions
  # on your system were taken. It's perfectly fine and recommended to leave
  # this value at the release version of the first install of this system.
  # Before changing this value read the documentation for this option
  # (e.g. man configuration.nix or on https://nixos.org/nixos/options.html).
  system.stateVersion = "24.05"; # Did you read the comment?
}

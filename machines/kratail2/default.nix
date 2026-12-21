# Work Mac configuration (Tailscale)
{
  config,
  lib,
  inputs,
  pkgs,
  ...
}:
let
  ai = import ../../home/ai.nix {
    inherit pkgs;
    goCache = "${config.home-manager.users.kradalby.home.homeDirectory}/Library/Caches/go-build";
  };
  client = import ../../common/models.nix;
  modelSync = import ../../modules/splash/models.nix {
    inherit pkgs;
    inherit (config.services.splash) modelDir;
  };
in
{
  imports = [
    ../../common/darwin/kradalby-base.nix
    ../../modules/splash
    ./rustic.nix
  ];

  # kratail2 is a 16-core / 128 GB box, so give the linux builder more than the
  # shared 8-core / 6 GiB default. onDemand is OFF: the VM also serves garnix CI
  # as an aarch64 builder over the tailnet (extra module below), and garnix can't
  # trigger the Mac-local on-demand wake — it only reaches the VM's tailnet IP
  # when the VM is already up. Always-on keeps it reliably present so garnix
  # prefers it over dev.oracfurt; when the Mac is off the node drops off the
  # tailnet and garnix falls back.
  nix-rosetta-builder = {
    cores = 12;
    memory = "16GiB";
    onDemand = false;

    # Let the tailscale auth below be driven with `ssh rosetta-builder` from the
    # Mac (the guest has no secret store, so `tailscale up` is interactive once).
    permitNonRootSshAccess = true;

    # Turn the builder VM into a garnix aarch64 build target ON THE TAILNET, so
    # garnix's SSH foothold lands in this disposable VM, never on the work Mac.
    # The guest runs PLAIN tailscale (no --ssh), so its :22 stays a normal sshd
    # that honours authorized_keys — the nix-ssh forced-command boundary works on
    # :22 directly (no second port, unlike dev.oracfurt). garnix realises here in
    # the sandbox and the tsnixcache watch daemon pushes the outputs.
    # `inputs` is the Mac's flake inputs (captured here, embedded into the guest
    # module) since the guest nixosSystem only has bare nixpkgs otherwise.
    potentiallyInsecureExtraNixosModule = {
      imports = [
        # nix-ssh system user + forced-command `nix-daemon --stdio` + trusted-users.
        # Same trusted builder key garnix already uses for gigabuilder/dev.oracfurt.
        ../../common/garnix-build-target.nix
        inputs.tsnixcache.nixosModules.tsnixcache-client
      ];

      # Plain node (NO --ssh, so :22 stays a normal sshd for the nix-ssh key).
      # No secret store in the guest, so auth interactively once per VM recreation:
      #   ssh rosetta-builder
      #   sudo tailscale up --hostname=rosetta-kratail2 --advertise-tags=tag:garnix-builder
      # Do NOT pass --accept-dns=false: the tsnixcache-client below pushes to the
      # MagicDNS name http://tsnixcache, so the guest must keep MagicDNS or `nix
      # copy` can't resolve the cache and pushes fail silently. Sanity-check with
      # `getent hosts tsnixcache`.
      services.tailscale.enable = true;

      services.tsnixcache-client = {
        enable = true;
        package = inputs.tsnixcache.packages.aarch64-linux.default;
        publicKey = (import ../../metadata/tsnixcache.nix).publicKey;
        substituters = [ ];
        watch.enable = true;
      };

      # The guest has no secret store, so `tailscale up` is run interactively
      # once (repeated only when the VM is recreated). Give `builder` sudo for it.
      # mkForce: the rosetta base image pins sudo off (debugInsecurely=false).
      security.sudo.enable = lib.mkForce true;
      security.sudo.wheelNeedsPassword = lib.mkForce false;
      users.users.builder.extraGroups = [ "wheel" ];
    };
  };

  # Work-specific overrides
  home-manager.users.kradalby = {
    imports = [ ../../home/atuin.nix ];
    # Same client config as personal, but a SEPARATE atuin account (own user +
    # key, set up at runtime) so work history never mixes with krair/dev.ldn.
    my.atuin.enable = true;

    my.packages.ai.enable = false;
    home.packages = [ pkgs.master.opencode ];
    my.mcp.work = true;
    my.ai.opencode.providers.splash = lib.recursiveUpdate ai.opencode.providers.splash {
      settings.baseURL = "http://localhost:${toString config.services.splash.port}/v1";
    };

    programs.git.settings.user = {
      email = lib.mkForce "kristoffer@tailscale.com";
    };

    home.sessionVariables = {
      TS_NIX_SHELL_XCODE_VERSION = "15.4";
      TS_NIX_SHELL_XCODE_WRAPPER_DISABLED = "1";
    };
  };

  services.syncthing.devices = {
    "kradalby-llm" = {
      id = "NCR7O6Z-XRY3NIN-XKHAZOE-2EUNNP5-PZ7H53H-47BK2YF-PDWEMQB-FLC4DQU";
    };
  };

  # Userspace Tailscale node on the kradalby.no tailnet, alongside the
  # work Tailscale GUI app. kradalby.no is the default SaaS coordination
  # server, so no --login-server. No agenix on darwin → authenticate
  # interactively once with `tailscale-kradalby up`.
  # The secondary node needs tag:kradalby and approval for svc:ollama.
  # Check the VIP and client grants in infrastructure/tailscale on replacement.
  services.tailscales.kradalby = {
    enable = true;
    extraSetFlags = [
      "--hostname=kradalby"
      "--ssh=true"
      "--accept-routes=true"
      "--accept-dns=true"
    ];
  };

  # Monitoring cannot call the inference VIP. Probe the same proxy locally
  # and use the laptop's existing Rustic Pushgateway route.
  launchd.user.agents.splash-health = {
    serviceConfig = {
      RunAtLoad = true;
      StartInterval = 300;
    };
    command = toString (
      pkgs.writeShellScript "splash-health" ''
        set -euo pipefail
        state=${lib.escapeShellArg config.services.splash.stateDir}
        success=0
        if [[ -f "$state/paused" || -f "$state/stopped" ]]; then
          success=-1
        elif /usr/bin/curl -fsS --max-time 10 http://127.0.0.1:${toString config.services.splash.tailscale.proxyPort}/v1/models |
          ${lib.getExe pkgs.jq} -e --arg id ${lib.escapeShellArg client.id} 'any(.data[]; .id == $id)' >/dev/null; then
          success=1
        fi
        printf 'splash_model_available %s\n' "$success" |
          /usr/bin/curl -fsS --max-time 15 -X PUT --data-binary @- \
            http://pushgateway/metrics/job/splash/instance/kratail2
      ''
    );
  };

  services.splash = {
    enable = true;
    mode = "user";
    model = {
      id = modelSync.modelId;
      targetPath = modelSync.modelPath;
      inherit (modelSync) draftPath projectorPath;
      sync = modelSync;
    };
    # Leave room for Rosetta, macOS and allocations outside Metal.
    maxMemory = "96G";
    maxContext = toString client.context;
    concurrency = 2;
    maxCacheDisk = "64G";
    idleRelease = "off";
    extraArgs = [
      "--kv-format"
      "int8"
    ];
    tailscale = {
      instance = "kradalby";
      serviceName = "ollama";
      # Keep the legacy HTTP entry while clients move to HTTPS.
      ports = [
        80
        443
      ];
    };
  };

  services.syncthing.folders = {
    "/storage/software".enable = false;
    "/storage/books".enable = false;
    "/storage/pictures".enable = false;
    "/storage/backup".enable = false;
    "Sync".enable = false;

    "llm-git" = {
      id = "f6vv9-fsjeq";
      path = "/Users/kradalby/git";
      devices = [ "kradalby-llm" ];
      type = "sendreceive";
      ignorePatterns = [
        # macOS
        ".DS_Store"
        "._*"
        ".Spotlight-V100"
        ".Trashes"
        ".fseventsd"
        ".TemporaryItems"

        # VCS (keep .git for LLM access to history)
        ".jj"

        # Dependencies and build output
        "node_modules"
        ".gopath"
        "vendor"
        ".next"
        "dist"

        # Dev tools
        ".direnv"
        "result"
        ".devenv"
        ".pre-commit-hooks"
      ];
    };
  };

  homebrew = {
    casks = [
      "monitorcontrol"
      "slack"
      "slack-cli"
      "utm"
      "zoom"
    ];
  };
}

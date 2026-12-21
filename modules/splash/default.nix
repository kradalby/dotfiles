{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.splash;
  vip = cfg.tailscale;
  advertise = vip.serviceName != null;
  systemMode = cfg.mode == "system";
  user = if systemMode then cfg.user else config.system.primaryUser;
  account = config.users.users.${if user == null then "" else user} or { };
  homeDir = if (account.home or null) == null then null else toString account.home;
  # nix-darwin can use an existing account without managing its UID.
  configuredUid = builtins.tryEval (account.uid or null);
  localEndpoint = "${cfg.listenAddress}:${toString cfg.port}";
  proxyEndpoint = "127.0.0.1:${toString vip.proxyPort}";
  serveOptions = {
    "--model" = cfg.model.id;
    "--model-dir" = cfg.model.targetPath;
    "--draft-model" = cfg.model.draftPath;
    "--host" = cfg.listenAddress;
    "--port" = toString cfg.port;
    "--max-memory" = cfg.maxMemory;
    "--max-context" = cfg.maxContext;
    "--max-concurrent-requests" = toString cfg.concurrency;
    "--max-cache-disk" = cfg.maxCacheDisk;
    "--idle-release" = cfg.idleRelease;
  }
  // lib.optionalAttrs (cfg.model.projectorPath != null) { "--mmproj" = cfg.model.projectorPath; }
  // lib.optionalAttrs (cfg.maxCacheDisk != "0") { "--cache-dir" = cfg.cacheDir; };
  serveFlags = [
    "--offline"
    "--no-webui"
  ]
  ++ lib.optional (cfg.model.projectorPath == null) "--language-only"
  ++ lib.optional (cfg.maxCacheDisk != "0") "--persistent-cache";
  reservedFlags =
    builtins.attrNames serveOptions
    ++ serveFlags
    ++ [
      "--api-key"
      "--cache-dir"
      "--draft-revision"
      "--help"
      "--language-only"
      "--mmproj"
      "--persistent-cache"
      "--revision"
      "-h"
      "--"
    ];
  serveArgs = lib.concatLists (
    lib.mapAttrsToList (flag: value: [
      flag
      value
    ]) serveOptions
  );
  start = pkgs.writeShellScript "splash-serve" ''
    set -eu
    umask 077
    /bin/mkdir -p ${lib.escapeShellArg cfg.stateDir}
    exec >>${lib.escapeShellArg "${cfg.stateDir}/splash.log"} 2>&1
    ${lib.optionalString (!systemMode) ''
      if [[ -f ${lib.escapeShellArg "${cfg.stateDir}/stopped"} ]]; then exit 0; fi
      /bin/rm -f ${lib.escapeShellArg "${cfg.stateDir}/paused"}
    ''}
    ${lib.getExe cfg.model.sync}
    unset SPLASH_API_KEY
    exec ${
      lib.escapeShellArgs (
        [
          cfg.executable
          "serve"
        ]
        ++ serveArgs
        ++ serveFlags
        ++ cfg.extraArgs
      )
    }
  '';
  proxyConfig = pkgs.writeText "splash.Caddyfile" ''
    {
      admin off
      auto_https off
      persist_config off
    }
    (upstream) {
      reverse_proxy ${localEndpoint} {
        header_up Host 127.0.0.1:${toString cfg.port}
      }
    }
    :${toString vip.proxyPort} {
      bind 127.0.0.1

      @models {
        method GET HEAD
        path /v1/models
      }
      @inference {
        method POST
        path /v1/chat/completions /v1/chat/completions/count_tokens /v1/completions /v1/messages /v1/messages/count_tokens /v1/responses
      }
      handle @models {
        import upstream
      }
      handle @inference {
        import upstream
      }
      handle {
        respond 404
      }
    }
  '';
  startProxy = pkgs.writeShellScript "splash-proxy" ''
    set -eu
    umask 077
    /bin/mkdir -p ${lib.escapeShellArg cfg.stateDir}
    exec >>${lib.escapeShellArg "${cfg.stateDir}/proxy.log"} 2>&1
    exec ${lib.getExe pkgs.caddy} run --adapter caddyfile --config ${proxyConfig}
  '';
  job = command: {
    inherit command;
    serviceConfig = {
      RunAtLoad = true;
      KeepAlive.SuccessfulExit = false;
      ThrottleInterval = 30;
      ExitTimeOut = 50;
      EnvironmentVariables = {
        HOME = homeDir;
        PATH = "/usr/bin:/bin";
      };
    }
    // lib.optionalAttrs (systemMode && user != null) { UserName = user; };
  };
  launchJobs = {
    splash = lib.recursiveUpdate (job "${start}") {
      serviceConfig = {
        ProcessType = "Interactive";
        EnvironmentVariables.SPLASH_DATA_DIR = cfg.stateDir;
      };
    };
  }
  // lib.optionalAttrs advertise { splash-proxy = job "${startProxy}"; };
  absolutePath = lib.types.strMatching "/.+";
in
{
  options.services.splash = {
    enable = lib.mkEnableOption "Splash local inference";
    mode = lib.mkOption {
      type = lib.types.enum [
        "user"
        "system"
      ];
      default = "user";
      description = "Run as the primary user's LaunchAgent or as a non-root LaunchDaemon.";
    };
    user = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Existing non-root account declared in users.users for system mode.";
    };
    package = lib.mkPackageOption pkgs "splash" { };
    executable = lib.mkOption {
      type = absolutePath;
      default = lib.getExe cfg.package;
      defaultText = lib.literalExpression "lib.getExe config.services.splash.package";
      description = "Splash foreground CLI executable.";
    };
    stateDir = lib.mkOption {
      type = absolutePath;
      default = "${if homeDir == null then "" else homeDir}/Library/Application Support/Splash Service";
      defaultText = lib.literalExpression ''"$SERVICE_HOME/Library/Application Support/Splash Service"'';
      description = "Writable directory for Splash's local model assemblies, thinking key, and service logs.";
    };
    modelDir = lib.mkOption {
      type = absolutePath;
      default = "${cfg.stateDir}/models";
      defaultText = lib.literalExpression ''"''${config.services.splash.stateDir}/models"'';
      description = "Persistent storage for the pinned model snapshots.";
    };
    cacheDir = lib.mkOption {
      type = absolutePath;
      default = "${cfg.stateDir}/prefix-cache";
      defaultText = lib.literalExpression ''"''${config.services.splash.stateDir}/prefix-cache"'';
      description = "Persistent Splash SSD prefix-cache directory.";
    };
    model = lib.mkOption {
      type = lib.types.submodule {
        options = {
          id = lib.mkOption {
            type = lib.types.str;
            description = "API-visible Splash model ID in OWNER/REPO[:VARIANT] form.";
          };
          targetPath = lib.mkOption {
            type = absolutePath;
            description = "Provisioned local target model directory or GGUF file.";
          };
          draftPath = lib.mkOption {
            type = absolutePath;
            description = "Provisioned local DFlash2 draft directory.";
          };
          projectorPath = lib.mkOption {
            type = lib.types.nullOr absolutePath;
            default = null;
            description = "Provisioned local GGUF vision projector file for the pinned snapshot. Null serves text only.";
          };
          sync = lib.mkOption {
            type = lib.types.package;
            description = "Prefetch command that provisions and checks the pinned model files.";
          };
        };
      };
      description = "Pinned target and draft supplied by the model manifest and provisioner.";
    };
    listenAddress = lib.mkOption {
      type = lib.types.enum [
        "127.0.0.1"
        "localhost"
      ];
      default = "127.0.0.1";
      description = "Loopback address for the local Splash API.";
    };
    port = lib.mkOption {
      type = lib.types.port;
      default = 11434;
      description = "Local Splash API port.";
    };
    maxMemory = lib.mkOption {
      type = lib.types.str;
      default = "auto";
      example = "80G";
      description = "Splash's Metal allocation ceiling passed to --max-memory.";
    };
    maxContext = lib.mkOption {
      type = lib.types.str;
      default = "128K";
      description = "Context ceiling passed to --max-context.";
    };
    concurrency = lib.mkOption {
      type = lib.types.ints.between 1 8;
      default = 2;
      description = "Maximum concurrent generation requests.";
    };
    maxCacheDisk = lib.mkOption {
      type = lib.types.str;
      default = "auto";
      example = "64G";
      description = "SSD prefix-cache quota passed to --max-cache-disk. Set to 0 to disable the cache.";
    };
    idleRelease = lib.mkOption {
      type = lib.types.str;
      default = "off";
      description = "Idle weight release timer. Off keeps the model loaded while the service runs.";
    };
    extraArgs = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [
        "--kv-format"
        "int8"
      ];
      description = "Additional Splash serve arguments, such as precision and queue settings.";
    };
    tailscale = {
      serviceName = lib.mkOption {
        type = lib.types.nullOr (lib.types.strMatching "[a-z0-9]([a-z0-9-]*[a-z0-9])?");
        default = null;
        description = "Existing named Tailscale Service to advertise, without the svc: prefix.";
      };
      instance = lib.mkOption {
        type = lib.types.str;
        default = "kradalby";
        description = "Tagged Darwin Tailscale instance to advertise through.";
      };
      proxyPort = lib.mkOption {
        type = lib.types.port;
        default = 11435;
        description = "Loopback port for the Tailscale inference proxy.";
      };
      ports = lib.mkOption {
        type = lib.types.nonEmptyListOf (
          lib.types.enum [
            80
            443
          ]
        );
        default = [ 80 ];
        description = "Ports declared for the existing Service in the tailnet control plane.";
      };
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        assertions = [
          {
            assertion = pkgs.stdenv.hostPlatform.isDarwin && pkgs.stdenv.hostPlatform.isAarch64;
            message = "splash: Apple Silicon Darwin is required.";
          }
          {
            assertion =
              user != null
              && user != "root"
              && homeDir != null
              && (!configuredUid.success || configuredUid.value != 0);
            message = "splash: select a non-root user with a declared home directory.";
          }
          {
            assertion = cfg.port > 0 && (!advertise || (vip.proxyPort > 0 && vip.proxyPort != cfg.port));
            message = "splash: the API and proxy need distinct, nonzero ports.";
          }
          {
            assertion = lib.all (
              arg: !(lib.elem (lib.head (lib.splitString "=" arg)) reservedFlags)
            ) cfg.extraArgs;
            message = "splash: extraArgs cannot override module-managed or authentication arguments.";
          }
          {
            assertion = !advertise || (config.services.tailscales.${vip.instance}.enable or false);
            message = "splash: enable the tagged Tailscale instance before advertising a Service.";
          }
        ];

        environment.systemPackages = [
          cfg.model.sync
        ]
        ++ lib.optional (!systemMode) (
          import ./control.nix {
            inherit pkgs;
            inherit (cfg) stateDir;
            label = config.launchd.user.agents.splash.serviceConfig.Label;
          }
        );
      }
      (lib.mkIf (!systemMode) { launchd.user.agents = launchJobs; })
      (lib.mkIf systemMode { launchd.daemons = launchJobs; })
      (lib.mkIf advertise {
        services.tailscales.${vip.instance}.services.${vip.serviceName}.endpoints =
          lib.getAttrs (map (port: "tcp:${toString port}") vip.ports)
            {
              "tcp:80" = "http://${proxyEndpoint}";
              "tcp:443" = "tls-terminated-tcp://${proxyEndpoint}";
            };
      })
    ]
  );
}

{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  system = pkgs.stdenv.hostPlatform.system;
  webappPort = 9120;
  # OpenAI-compatible API; Hermes' default port, loopback by default.
  apiPort = 8642;
  cdpPort = 9222;
  tailscale = "${config.services.tailscale.package}/bin/tailscale";
  inherit (config.services) tailremote;

  hub = import ../../metadata/mcp.nix;

  claudeToken = config.services.setec-secrets.claude-hermes.path;
  # Reads the token per spawn, so a renewed token needs no restart and never
  # lands in .env or the store.
  claude = pkgs.writeShellScript "claude-hermes" ''
    # No token: fail rather than fall through to some other cached login.
    CLAUDE_CODE_OAUTH_TOKEN=$(<${claudeToken}) || exit 1
    [ -n "$CLAUDE_CODE_OAUTH_TOKEN" ] || exit 1
    export CLAUDE_CODE_OAUTH_TOKEN
    exec ${lib.getExe pkgs.master.claude-code} "$@"
  '';

  # Every personal skill in rc/. Real files, not links: Hermes warns about a
  # skill that resolves outside its directory.
  skills = pkgs.runCommand "hermes-skills" { } ''
    cp -r --no-preserve=mode ${../../rc/skills} $out
    ${lib.concatStrings (
      lib.mapAttrsToList (name: dir: "cp -r ${dir} $out/${name}\n") (
        import ../../home/command-skills.nix { inherit lib pkgs; }
      )
    )}
  '';

  claudePlugin = "${inputs.hermes-official-plugins}/claude-subscription-directsdk";
  settings = {
    # ChatGPT via device-code OAuth (`hermes auth add openai-codex`).
    model = {
      provider = "openai-codex";
      default = "gpt-6.3-astra";
    };
    fallback_providers = [
      {
        provider = "claude-subscription-directsdk-experimental";
        model = "sonnet";
      }
    ];
    # Aux tasks follow the main model; never a paid OpenRouter lane.
    auxiliary.free_only = true;
    # No Nous free-tier identity behind our back.
    nous.guest = false;

    # SSO only, so the Webapp redirects straight to tsidp. The password login
    # (hermes-env.age) is the fallback: drop this while the idp is down.
    plugins.disabled = [ "basic" ];

    plugins.entries.claude-subscription-directsdk-experimental.settings = {
      # Not "stop": a setup-token gets no plan usage from Claude Code, so the
      # pre-check fails and every turn is refused. Extra usage off on the
      # account is the guard.
      extra_usage = "notify";
      claude_code_telemetry = false;
      max_concurrent = 2;
    };

    # Speed bump, not a boundary. `smart` lets the auxiliary model clear
    # flagged commands and asks when unsure. Not "off": that also skips the
    # prompt on untrusted MCP groups. "always" answers can't persist: the
    # managed overlay pins the allowlist empty.
    command_allowlist = [ ];
    approvals = {
      mode = "smart";
      # Nobody is there to answer, so flagged commands run unreviewed.
      # Untrusted MCP groups stay refused.
      cron_mode = "approve";
      single_query_mode = "deny";
      unattended_mode = "deny";
    };

    # Read-only to Hermes; its own ~/.hermes/skills wins on a name clash.
    skills = {
      external_dirs = [ "${skills}" ];
      # The default of 60 cuts off what a skill is not for.
      index_desc_limit = 120;
    };

    # The headed Chromium below, which a remote viewer also sees.
    browser.cdp_url = "http://127.0.0.1:${toString cdpPort}";

    # ddgs searches; extract falls back to the anonymous free-tier ring.
    # A key turning up in .env must not switch a vendor to its paid path.
    web = {
      search_backend = "ddgs";
      keyless_fallback = true;
      provider_tier = lib.genAttrs [
        "exa"
        "parallel"
        "firecrawl"
        "keenable"
      ] (_: "free");
    };

    # The groups that the tailnet policy gives tag:assistant on mcp-gate. It
    # opens the later ones only after an approval in tsjit; they are loaded
    # always, so that the agent finds the tool, is refused and knows what to ask.
    # Untrusted ones ask per call and are refused in cron. Only research is
    # read-only enough to run ungated.
    mcp_servers =
      lib.genAttrs'
        [
          "dev"
          "research"
          "personal"
          # elevated
          "infra"
          "picnic-write"
          "cook-write"
          # critical
          "github-write"
          "kvm-studio-ldn"
          "kvm-black"
          "kvm-core-ldn"
          "kvm-core-tjoda"
        ]
        (
          g:
          lib.nameValuePair "hub-${g}" {
            url = "${hub.url}/mcp/${g}";
            trust = if g == "research" then "full" else "untrusted";
          }
        )
      // {
        # Direct, not through the hub: tsjit must see the device that asks.
        # Asking opens nothing, so it needs no prompt of its own.
        tsjit = {
          url = "https://tsjit.dalby.ts.net:8443/mcp";
          trust = "full";
        };
      };

    # Behind Tailscale Serve; public_url turns on the auth gate (tsidp SSO).
    webapp = {
      enabled = true;
      host = "127.0.0.1";
      port = webappPort;
      public_url = "https://hermes.dalby.ts.net";
    };
  };
in
{
  # Untrusted: no sudo, no SSH keys, no infra credentials.
  users.users.hermes = {
    isNormalUser = true;
    # Scheduler and gateway run without anyone logged in.
    linger = true;
  };

  age.secrets.hermes-env = {
    file = ../../secrets/hermes-env.age;
    owner = "hermes";
  };
  # Webapp SSO through tsidp (HERMES_DASHBOARD_OIDC_{ISSUER,CLIENT_ID,CLIENT_SECRET}).
  age.secrets.hermes-oidc = {
    file = ../../secrets/hermes-oidc.age;
    owner = "hermes";
  };
  # API_SERVER_KEY: Hermes will not serve its API without one.
  age.secrets.hermes-api = {
    file = ../../secrets/hermes-api.age;
    owner = "hermes";
  };

  # Long-lived `claude setup-token` token. setec's restartUnits only reaches
  # system units; the wrapper above rereads the file instead.
  services.setec-secrets.claude-hermes = {
    secret = "claude/kradalby/oauth-token";
    owner = "hermes";
  };

  # Managed scope: overlays config.yaml on every load, leaf by leaf, so the
  # agent can't edit these values away. New sibling keys still get through.
  environment.etc."hermes/config.yaml".source =
    (pkgs.formats.yaml { }).generate "hermes-managed.yaml"
      settings;

  # Loopback listeners published on the node's own name. Serve keeps the
  # mapping in tailscaled state; stop removes only these ports.
  systemd.services.hermes-tailscale-serve = {
    description = "Publish the Hermes Webapp, API and TailRemote with Tailscale Serve";
    wants = [ "tailscaled.service" ];
    # Serve config is read-modify-write; don't race the other writers.
    after = [
      "tailscaled.service"
      "tailscaled-serve-config.service"
    ];
    wantedBy = [ "multi-user.target" ];
    # Keep retrying until the node is enrolled.
    unitConfig.StartLimitIntervalSec = 0;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      # Bounded so a not-yet-enrolled node doesn't hold up boot; retried.
      ExecStartPre = "${tailscale} wait --timeout=60s";
      ExecStart = [
        "${tailscale} serve --bg --https=443 http://127.0.0.1:${toString webappPort}"
        "${tailscale} serve --bg --https=${toString tailremote.httpsPort} http://127.0.0.1:${toString tailremote.port}"
        "${tailscale} serve --bg --https=${toString apiPort} http://127.0.0.1:${toString apiPort}"
      ];
      ExecStop = [
        "${tailscale} serve --https=443 off"
        "${tailscale} serve --https=${toString tailremote.httpsPort} off"
        "${tailscale} serve --https=${toString apiPort} off"
      ];
      # tailscaled can drop between `wait` and `serve`.
      # `serve --bg` is idempotent, so a retry after a partial publish converges.
      Restart = "on-failure";
      RestartSec = 30;
    };
  };

  home-manager = {
    useGlobalPkgs = true;
    useUserPackages = true;
    users.hermes = { lib, ... }: {
      imports = [ inputs.hermes-agent.homeManagerModules.default ];

      home.stateVersion = "26.05";

      programs.hermes-agent.enable = true;

      # Not extraPlugins: Hermes snapshots provider plugins with copytree, which
      # keeps the store's read-only modes, and its rename of that copy then
      # fails with EACCES. A writable copy loads.
      # shortcut: drop once upstream plugin_reload makes snapshots writable.
      home.activation.hermesClaudePlugin = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        p=$HOME/.hermes/plugins
        run rm -rf "$p/claude-subscription-directsdk" "$p/nix-managed-claude-subscription-directsdk"
        run mkdir -p "$p"
        run cp -rL --no-preserve=mode ${claudePlugin} "$p/claude-subscription-directsdk"
      '';

      services.hermes-agent = {
        enable = true;
        gateway.enable = true;
        package = inputs.hermes-agent.packages.${system}.messaging;
        # Free web search; the venv is read-only, so no lazy install.
        extraDependencyGroups = [ "ddgs" ];
        # Telegram and Discord tokens + allowlists; Webapp OIDC client.
        environmentFiles = [
          config.age.secrets.hermes-env.path
          config.age.secrets.hermes-oidc.path
          config.age.secrets.hermes-api.path
        ];
        environment.CLAUDE_SUBSCRIPTION_DIRECTSDK_COMMAND = "${claude}";

        inherit settings;
      };

      # Display for GUI apps Hermes opens; the gateway starts before the
      # session, so it cannot inherit these.
      systemd.user.services.hermes-agent = {
        Service.Environment = [
          "WAYLAND_DISPLAY=wayland-1"
          "DISPLAY=:0"
        ];
        # Activation copies the decrypted env into ~/.hermes/.env, but a
        # rotated secret keeps its path; restart on new ciphertext instead.
        Unit.X-Restart-Triggers = map (builtins.hashFile "sha256") [
          ../../secrets/hermes-env.age
          ../../secrets/hermes-oidc.age
          ../../secrets/hermes-api.age
        ];
      };

      systemd.user.services.hermes-browser = {
        Unit = {
          Description = "Chromium for Hermes, driven over CDP";
          PartOf = [ "graphical-session.target" ];
          After = [ "graphical-session.target" ];
        };
        Install.WantedBy = [ "graphical-session.target" ];
        Service = {
          # Dedicated profile: Chromium ignores remote debugging on the default
          # one. The port binds loopback only.
          ExecStart = lib.escapeShellArgs [
            (lib.getExe pkgs.chromium)
            "--user-data-dir=/home/hermes/.local/share/hermes-browser"
            "--remote-debugging-port=${toString cdpPort}"
            "--ozone-platform=wayland"
            "--no-first-run"
            "--no-default-browser-check"
            # Autologin leaves no password to unlock a keyring with.
            "--password-store=basic"
          ];
          Restart = "always";
          RestartSec = 5;
        };
      };
    };
  };

  # As in common/home.nix: keep activation active so a switch re-runs it.
  systemd.services.home-manager-hermes.serviceConfig.RemainAfterExit = lib.mkForce true;
}

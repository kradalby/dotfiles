{ pkgs, self }:
let
  inherit (pkgs) lib;
  mac = self.darwinConfigurations.kratail2;
  inherit (mac) config;
  cfg = config.services.splash;
  valid =
    host: lib.all (a: a.assertion || !(lib.hasPrefix "splash:" a.message)) host.config.assertions;
  change = module: mac.extendModules { modules = [ module ]; };
  system = change {
    services.splash = {
      mode = lib.mkForce "system";
      user = config.system.primaryUser;
    };
  };
  agent = config.launchd.user.agents.splash;
  daemon = system.config.launchd.daemons.splash;
  resized = change { services.splash.maxContext = lib.mkForce "32K"; };
  manifest = import ../modules/splash/models-manifest.nix;
  client = (import ../home/ai.nix { inherit lib; }).opencode;
  hasOllamaCask = cfg: lib.any (cask: (cask.name or cask) == "ollama-app") cfg.homebrew.casks;
  legacyJobs = [
    "inference"
    "inference-models"
    "inference-proxy"
    "ollama"
    "ollama-models"
    "ollama-proxy"
  ];

  targetRevision = lib.concatStrings (lib.replicate 40 "a");
  draftRevision = lib.concatStrings (lib.replicate 40 "b");
  fixtureFile = contents: {
    bytes = builtins.stringLength contents;
    sha256 = builtins.hashString "sha256" contents;
  };
  fixture = {
    id = "test/model:Q4";
    backend = "gguf";
    target = {
      repo = "test/model";
      revision = targetRevision;
      subdir = "Q4";
      files = {
        "Q4/shard.gguf" = fixtureFile "12345";
        "Q4/reusable.gguf" = fixtureFile "67890";
      };
    };
    draft = {
      repo = "test/draft";
      revision = draftRevision;
      subdir = ".";
      files = {
        "config.json" = fixtureFile "123";
      };
    };
  };
  fakeHub = pkgs.writeShellScriptBin "hf" ''
    set -eu
    test "$HF_HUB_DISABLE_XET" = 1
    test "$1 $4 $6" = 'download --revision --cache-dir'
    printf '%s\n' "$2 $3 $5 ''${8-}" >> "$TMPDIR/downloads"
    case "$2 $3 $5" in
      "test/model Q4/shard.gguf ${targetRevision}")
        content=12345
        if [[ -f "$TMPDIR/bad-target" ]]; then content=00000; fi
        ;;
      "test/draft config.json ${draftRevision}")
        test -f "$TMPDIR/allow-draft" || exit 1
        content=123 ;;
      *) exit 2 ;;
    esac
    repo="''${2/\//--}"
    dest="$7/models--$repo/snapshots/$5/$3"
    mkdir -p "$(dirname "$dest")"
    printf '%s' "$content" > "$dest"
  '';
  sync = import ../modules/splash/models.nix {
    inherit pkgs;
    modelDir = "/splash-test-models";
    manifest = fixture;
    hubPackage = fakeHub;
  };
  probe = ../machines/kratail2/check-splash.py;
in
assert cfg.enable && cfg.mode == "user" && valid mac;
assert valid system;
assert config.system.primaryUser != null;
assert cfg.listenAddress == "127.0.0.1";
assert agent.serviceConfig.RunAtLoad;
assert agent.serviceConfig.KeepAlive.SuccessfulExit == false;
assert agent.serviceConfig.ProcessType == "Interactive";
assert (agent.serviceConfig.EnvironmentVariables.SPLASH_API_KEY or "") == "";
assert cfg.model.id == manifest.id;
assert cfg.model.targetPath == cfg.model.sync.modelPath;
assert cfg.model.draftPath == cfg.model.sync.draftPath;
assert agent.command != resized.config.launchd.user.agents.splash.command;
assert !(config.launchd.agents ? splash || config.launchd.daemons ? splash);
assert !(system.config.launchd.user.agents ? splash);
assert daemon.serviceConfig.UserName == config.system.primaryUser;
assert daemon.command == agent.command;
assert lib.all (
  name:
  !(builtins.hasAttr name config.launchd.user.agents)
  && !(builtins.hasAttr name config.launchd.agents)
  && !(builtins.hasAttr name config.launchd.daemons)
) legacyJobs;
assert !hasOllamaCask config;
assert hasOllamaCask self.darwinConfigurations.krair.config;
assert client.providers.splash.settings.baseURL == "https://ollama.dalby.ts.net/v1";
assert builtins.attrNames client.providers.splash.models == [ cfg.model.id ];
assert config.launchd.user.agents ? splash-proxy;
assert
  config.services.tailscales.${cfg.tailscale.instance}.services.${cfg.tailscale.serviceName}.endpoints
  == {
    "tcp:80" = "http://127.0.0.1:${toString cfg.tailscale.proxyPort}";
    "tcp:443" = "tls-terminated-tcp://127.0.0.1:${toString cfg.tailscale.proxyPort}";
  };
assert
  !(valid (change {
    services.splash.tailscale.proxyPort = lib.mkForce cfg.port;
  }));
assert
  !(valid (change {
    services.splash.extraArgs = lib.mkForce [ "--api-key=unexpected" ];
  }));
assert lib.all (host: !(host.config.services.splash.enable or false)) (
  builtins.attrValues (removeAttrs self.darwinConfigurations [ "kratail2" ])
);
pkgs.runCommand "splash-check"
  {
    nativeBuildInputs = with pkgs; [
      python3
      pyright
      ruff
    ];
  }
  ''
    ruff check --select ANN,UP,SIM,B,I --line-length 100 ${probe}
    ruff format --check --line-length 100 ${probe}
    echo '{"typeCheckingMode":"strict"}' > "$TMPDIR/pyrightconfig.json"
    pyright --project "$TMPDIR/pyrightconfig.json" ${probe}

    # Put the declared model paths under the build's writable temp directory.
    sed "s@/splash-test-models@$TMPDIR/models@g" ${lib.getExe sync} > sync
    target="$TMPDIR/models${lib.removePrefix "/splash-test-models" sync.modelPath}"
    draft="$TMPDIR/models${lib.removePrefix "/splash-test-models" sync.draftPath}"
    export HF_HUB_CACHE="$TMPDIR/shared-hub"
    shared="$HF_HUB_CACHE/models--test--model/snapshots/${targetRevision}/Q4"
    mkdir -p "$shared"
    printf '67890' > "$shared/reusable.gguf"
    printf '00000' > "$shared/shard.gguf"
    expect_sync_failure() {
      if bash sync; then
        echo "$1" >&2
        exit 1
      fi
    }

    touch "$TMPDIR/bad-target"
    expect_sync_failure "Expected corrupt target download to be rejected"
    test "$(wc -l < "$TMPDIR/downloads")" -eq 1
    test ! -e "$target"
    test ! -e "$draft"
    rm "$TMPDIR/bad-target"
    expect_sync_failure "Expected the first draft download to fail"
    test ! -e "$target"
    test ! -e "$draft"
    grep -Fxq 'test/model Q4/shard.gguf ${targetRevision} --force-download' "$TMPDIR/downloads"
    touch "$TMPDIR/allow-draft"
    bash sync
    test "$(cat "$target/shard.gguf")" = 12345
    test "$(cat "$target/reusable.gguf")" = 67890
    test "$(cat "$draft/config.json")" = 123
    test "$(wc -l < "$TMPDIR/downloads")" -eq 4

    rm "$TMPDIR/allow-draft"
    mv "$shared/reusable.gguf" "$TMPDIR/reusable.gguf"
    bash sync
    test "$(wc -l < "$TMPDIR/downloads")" -eq 4
    printf '54321' > "$target/shard.gguf"
    touch "$TMPDIR/bad-target"
    expect_sync_failure "Expected corrupt repair of a published snapshot to be rejected"
    test "$(wc -l < "$TMPDIR/downloads")" -eq 5
    rm "$TMPDIR/bad-target"
    bash sync
    test "$(cat "$target/shard.gguf")" = 12345
    test "$(wc -l < "$TMPDIR/downloads")" -eq 6
    test "$(tail -n1 "$TMPDIR/downloads")" = 'test/model Q4/shard.gguf ${targetRevision} --force-download'
    touch "$out"
  ''

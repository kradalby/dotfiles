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
  textOnly = change { services.splash.model.projectorPath = lib.mkForce null; };
  manifest = import ../modules/splash/models-manifest.nix;
  client = host: host.home-manager.users.${host.system.primaryUser}.my.mutableJson.opencode.value;
  localClient = client config;
  remoteClient = client self.darwinConfigurations.krair.config;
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
      projector = "mmproj-BF16.gguf";
      files = {
        "Q4/shard.gguf" = fixtureFile "12345";
        "Q4/reusable.gguf" = fixtureFile "67890";
        "mmproj-BF16.gguf" = fixtureFile "1234";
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
      "test/model mmproj-BF16.gguf ${targetRevision}")
        test -f "$TMPDIR/allow-projector" || exit 1
        content=1234 ;;
      "test/draft config.json ${draftRevision}")
        test -f "$TMPDIR/allow-draft" || exit 1
        content=123 ;;
      *) exit 2 ;;
    esac
    repo="''${2/\//--}"
    dest="$7/models--$repo/snapshots/$5/$3"
    test ! -e "$dest" && test ! -L "$dest" || exit 3
    mkdir -p "$(dirname "$dest")"
    printf '%s' "$content" > "$dest"
  '';
  makeSync =
    manifest:
    import ../modules/splash/models.nix {
      inherit pkgs manifest;
      modelDir = "/splash-test-models";
      hubPackage = fakeHub;
    };
  sync = makeSync fixture;
  syncTextOnly = makeSync (
    fixture
    // {
      target = removeAttrs (
        fixture.target
        // {
          files = removeAttrs fixture.target.files [ fixture.target.projector ];
        }
      ) [ "projector" ];
    }
  );
  home = self.nixosConfigurations."dev.ldn".config.home-manager.users.kradalby.home;
  reconcileOpenCode =
    lib.replaceStrings [ home.homeDirectory ] [ "/splash-test-home" ]
      home.activation.opencodeSplash.data;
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
assert cfg.model.projectorPath != null && cfg.model.projectorPath == cfg.model.sync.projectorPath;
assert syncTextOnly.projectorPath == null;
assert valid textOnly && agent.command != textOnly.config.launchd.user.agents.splash.command;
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
assert lib.all (host: !hasOllamaCask host && host.homebrew.onActivation.cleanup == "zap") [
  config
  self.darwinConfigurations.krair.config
];
assert localClient.providers.splash.settings.baseURL == "http://localhost:${toString cfg.port}/v1";
assert remoteClient.providers.splash.settings.baseURL == "https://ollama.dalby.ts.net/v1";
assert builtins.attrNames localClient.providers.splash.models == [ cfg.model.id ];
assert localClient.providers.splash.models == remoteClient.providers.splash.models;
assert
  localClient.providers.splash.models.${cfg.model.id}.modalities.input == [
    "text"
    "image"
  ];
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
pkgs.runCommand "splash-check" { nativeBuildInputs = [ pkgs.jq ]; } ''
  configDir="$TMPDIR/home/.config/opencode"
  mkdir -p "$configDir"
  settings="$configDir/opencode.json"
  cat > reconcile-opencode <<'SH'
  set -euo pipefail
  run() { "$@"; }
  ${reconcileOpenCode}
  SH
  sed -i "s@/splash-test-home@$TMPDIR/home@g" reconcile-opencode
  cat > "$settings" <<'JSON'
  {
    "model": "ollama/qwen35b:32k",
    "provider": {"ollama": {"name": "Ollama (kratail2)", "options": {"baseURL": "http://ollama.dalby.ts.net/v1"}}},
    "providers": {
      "ollama": {"name": "Ollama (kratail2)", "settings": {"baseURL": "http://ollama.dalby.ts.net/v1"}},
      "splash": {"models": {"custom": {}}},
      "custom": {"name": "Custom"}
    }
  }
  JSON
  bash reconcile-opencode
  jq -e --arg model ${lib.escapeShellArg cfg.model.id} '
    .provider.ollama == null and .providers.ollama == null and .model == "splash/\($model)"
    and .providers.splash.package == "@opencode/ai/providers/openai-compatible"
    and .providers.splash.name == "Splash (kratail2)"
    and .providers.splash.models.custom == {} and .providers.splash.models[$model] != null
    and .providers.splash.settings.baseURL == "https://ollama.dalby.ts.net/v1"
    and .providers.custom.name == "Custom"' "$settings"

  jq --arg model ${lib.escapeShellArg cfg.model.id} '
      .provider.ollama = {name: "Ollama (kratail2)", options: {baseURL: "http://localhost:11434/v1"}}
    | .providers.ollama = {name: "Custom", settings: {baseURL: "http://ollama.dalby.ts.net/v1"}}
    | .model = "ollama/custom"
    | .providers.splash.models[$model] += {modalities: {input: ["text"], output: ["text"]}, options: {temperature: 0.2}}' "$settings" > custom.json
  mv custom.json "$settings"
  bash reconcile-opencode
  jq -e --arg model ${lib.escapeShellArg cfg.model.id} '
    .providers.splash.models[$model].modalities == {input: ["text", "image"], output: ["text"]}
    and .providers.splash.models[$model].options.temperature == 0.2
    and .providers.splash.models.custom == {}
    and .model == "ollama/custom"
    and .provider.ollama.options.baseURL == "http://localhost:11434/v1"
    and .providers.ollama.name == "Custom"' "$settings"
  inode=$(stat -c %i "$settings")
  bash reconcile-opencode
  test "$(stat -c %i "$settings")" = "$inode"

  jq '.providers.splash.settings = {baseURL: "http://localhost:11434/v1", apiKey: "fixture"}' "$settings" > custom.json
  cp custom.json "$settings"
  bash reconcile-opencode
  cmp custom.json "$settings"
  jq 'del(.provider) | .providers.ollama.name = "Ollama (kratail2)"
      | .providers.splash.settings = {baseURL: "https://custom.invalid/v1"}' custom.json > "$settings"
  bash reconcile-opencode
  jq -e '.providers.splash.settings == {baseURL: "https://custom.invalid/v1"}
    and .providers.ollama == null and .model == null' "$settings"

  # Put the declared model paths under the build's writable temp directory.
  sed "s@/splash-test-models@$TMPDIR/models@g" ${lib.getExe sync} > sync
  target="$TMPDIR/models${lib.removePrefix "/splash-test-models" sync.modelPath}"
  draft="$TMPDIR/models${lib.removePrefix "/splash-test-models" sync.draftPath}"
  projector="$TMPDIR/models${lib.removePrefix "/splash-test-models" sync.projectorPath}"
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
  expect_sync_failure "Expected missing projector to block publication"
  test ! -e "$target"
  test ! -L "$projector"
  touch "$TMPDIR/allow-projector"
  expect_sync_failure "Expected the first draft download to fail"
  test ! -e "$target"
  test ! -e "$draft"
  grep -Fxq 'test/model Q4/shard.gguf ${targetRevision} --force-download' "$TMPDIR/downloads"
  touch "$TMPDIR/allow-draft"
  bash sync
  test "$(cat "$target/shard.gguf")" = 12345
  test "$(cat "$target/reusable.gguf")" = 67890
  test "$(cat "$draft/config.json")" = 123
  test "$(cat "$projector")" = 1234
  test "$(wc -l < "$TMPDIR/downloads")" -eq 6

  rm "$TMPDIR/allow-draft" "$TMPDIR/allow-projector"
  mv "$shared/reusable.gguf" "$TMPDIR/reusable.gguf"
  unlink "$projector"
  # A failed verification-cache write must never trigger a new transfer.
  mv "$TMPDIR/models/verified" "$TMPDIR/verified"
  touch "$TMPDIR/models/verified"
  bash sync
  unlink "$TMPDIR/models/verified"
  mv "$TMPDIR/verified" "$TMPDIR/models/verified"
  test "$(cat "$projector")" = 1234
  test "$(wc -l < "$TMPDIR/downloads")" -eq 6
  printf '54321' > "$target/shard.gguf"
  touch "$TMPDIR/bad-target"
  expect_sync_failure "Expected corrupt repair of a published snapshot to be rejected"
  test "$(wc -l < "$TMPDIR/downloads")" -eq 7
  rm "$TMPDIR/bad-target"
  bash sync &
  repair_pid=$!
  bash sync
  wait "$repair_pid"
  test "$(cat "$target/shard.gguf")" = 12345
  test "$(wc -l < "$TMPDIR/downloads")" -eq 8
  test "$(tail -n1 "$TMPDIR/downloads")" = 'test/model Q4/shard.gguf ${targetRevision} --force-download'
  touch "$out"
''

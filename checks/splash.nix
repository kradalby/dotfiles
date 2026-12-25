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
  client = host: host.home-manager.users.${host.system.primaryUser}.my.ai.opencode;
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
    printf '%s\n' "$2 $3 $5" >> "$TMPDIR/downloads"
    case "$2 $3 $5" in
      "test/model Q4/shard.gguf ${targetRevision}")
        content=12345
        if [[ -f "$TMPDIR/bad-target" ]]; then content=00000; fi
        ;;
      "test/model Q4/reusable.gguf ${targetRevision}") content=67890 ;;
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
    if [[ -f "$dest" ]]; then
      touch "$TMPDIR/reused-stage"
      exit 0
    fi
    mkdir -p "$(dirname "$dest")"
    blob="$7/models--$repo/blobs/''${3##*/}"
    if [[ "$3" = Q4/shard.gguf ]]; then
      blob="$7/models--$repo/blobs/${fixture.target.files."Q4/shard.gguf".sha256}"
    fi
    mkdir -p "$(dirname "$blob")"
    if [[ -f "$TMPDIR/interrupt" ]]; then
      printf 12 > "$blob.incomplete"
      exit 1
    fi
    if [[ -f "$TMPDIR/resume" ]]; then
      test "$(cat "$blob.incomplete")" = 12
      test "$#" -eq 7
    fi
    printf '%s' "$content" > "$blob"
    ln -s "$blob" "$dest"
  '';
  makeSync =
    manifest:
    import ../modules/splash/models.nix {
      inherit pkgs manifest;
      modelDir = "/splash-test-models";
      hubPackage = fakeHub;
    };
  control = import ../modules/splash/control.nix {
    inherit pkgs;
    label = agent.serviceConfig.Label;
    stateDir = "test state";
  };
  health = import ../modules/splash/health.nix { inherit pkgs; };
  proxyFor = import ../modules/splash/proxy.nix;
  proxy = pkgs.writeText "Caddyfile" (
    proxyFor (cfg // { stateDir = "test state"; })
    + ''
      :${toString cfg.port} {
        bind 127.0.0.1
        respond /v1/models "models"
      }
    ''
  );
  systemProxy = proxyFor system.config.services.splash;
  sync = makeSync fixture;
  nextRevision = makeSync (
    fixture
    // {
      target = fixture.target // {
        revision = lib.concatStrings (lib.replicate 40 "c");
        projector = null;
        files = { inherit (fixture.target.files) "Q4/shard.gguf"; };
      };
    }
  );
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
assert daemon.command != agent.command;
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
assert !(lib.hasInfix "@idle" systemProxy) && !(lib.hasInfix "@sync" systemProxy);
assert lib.hasInfix "rewrite * /v1/models" systemProxy;
assert self.darwinConfigurations.krair.config.launchd.user.agents ? splash-health;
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
pkgs.runCommand "splash-check" { } ''
  export HOME="$TMPDIR/home"
  mkdir -p "$HOME/Library/LaunchAgents"
  touch "$HOME/Library/LaunchAgents/${agent.serviceConfig.Label}.plist"
  launchctl() {
    case "$1" in
      print)
        if [[ "$2" == "gui/$(id -u)" ]]; then return 0; fi
        if [[ -f pending ]]; then rm pending loaded; return 0; fi
        test -f loaded && echo 'state = running' ;;
      bootout)
        if [[ -f fail ]]; then return 1; fi
        if [[ -f slow ]]; then
          test -f "test state/stopped" || return 1
          touch pending
          return 36
        fi
        rm loaded ;;
      bootstrap) test ! -f fail && test -f "$3" && touch loaded ;;
      kickstart) test -f loaded && touch restarted ;;
      *) return 1 ;;
    esac
  }
  export -f launchctl
  ctl=${lib.getExe control}
  "$ctl" invalid && exit 1 || test "$?" -eq 2
  test "$("$ctl" status)" = unloaded
  "$ctl" start
  test "$("$ctl" status)" = running
  touch fail
  if "$ctl" stop; then exit 1; fi
  test "$("$ctl" status)" = running
  rm fail
  "$ctl" pause
  test ! -f loaded
  test "$("$ctl" status)" = paused
  "$ctl" resume
  touch slow
  "$ctl" stop
  test ! -f loaded
  "$ctl" pause
  test "$("$ctl" status)" = stopped
  touch fail
  if "$ctl" start; then exit 1; fi
  test "$("$ctl" status)" = stopped
  rm fail slow

  state="test state" sync=false bash -e ${../modules/splash/prepare.sh}
  touch loaded
  "$ctl" start
  test -f restarted
  test "$("$ctl" status)" = running
  "$ctl" pause
  state="test state" sync=true bash -e ${../modules/splash/prepare.sh}
  test ! -e "test state/paused"
  if state="test state" sync=false bash -e ${../modules/splash/prepare.sh}; then exit 1; fi
  test ! -e "test state/syncing"

  (
    ${lib.getExe pkgs.caddy} run --adapter caddyfile --config ${proxy} &
    pid=$!
    trap 'kill "$pid"; wait "$pid" || true' EXIT
    health_reply() {
      ${lib.getExe pkgs.curl} -fsS --retry 5 --retry-connrefused --max-time 3 \
        http://127.0.0.1:${toString cfg.tailscale.proxyPort}/splash-health
    }
    test "$(health_reply)" = models
    touch "test state/syncing"
    test "$(health_reply)" = syncing
    for marker in paused stopped; do
      touch "test state/$marker"
      test "$(health_reply)" = idle
      rm "test state/$marker"
    done
  )
  curl() {
    case "''${!#}" in
      https://ollama.dalby.ts.net/splash-health)
        test "$reply" != offline || return 1
        printf '%s' "$reply" ;;
      http://pushgateway.dalby.ts.net/metrics/job/splash/instance/kratail2) cat ;;
      *) exit 2 ;;
    esac
  }
  export -f curl
  probe() {
    test "$(reply="$1" ${lib.getExe health})" = "splash_model_available $2"
  }
  probe '{"data":[{"id":"${manifest.id}"}]}' 1
  probe '{"data":[{"id":"wrong"}]}' 0
  probe offline 0
  probe idle -1
  probe syncing 2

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
  test -L "$TMPDIR/models/hub/models--test--model/snapshots/${targetRevision}/Q4/shard.gguf"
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
  blob=$(readlink -f "$target/shard.gguf")
  printf '54321' > "$target/shard.gguf"
  touch "$TMPDIR/bad-target"
  expect_sync_failure "Expected corrupt repair of a published snapshot to be rejected"
  test "$(cat "$target/shard.gguf")" = 54321
  test "$(wc -l < "$TMPDIR/downloads")" -eq 7
  rm "$TMPDIR/bad-target"
  touch "$TMPDIR/interrupt"
  expect_sync_failure "Expected interrupted transfer"
  mv "$TMPDIR/interrupt" "$TMPDIR/resume"
  recent="$TMPDIR/models/hub/.repair/${builtins.hashString "sha256" "recent"}"
  old="$TMPDIR/models/hub/.repair/${builtins.hashString "sha256" "old"}"
  mkdir -p "$recent" "$old"
  touch -d '8 days ago' "$old"
  bash sync &
  repair_pid=$!
  bash sync
  wait "$repair_pid"
  test "$(cat "$target/shard.gguf")" = 12345
  test "$(wc -l < "$TMPDIR/downloads")" -eq 9
  test "$(readlink -f "$target/shard.gguf")" = "$blob"
  test "$(cat "$blob")" = 12345
  test -d "$recent"
  test ! -e "$old"
  test ! -e "$TMPDIR/models/hub/.repair/${fixture.target.files."Q4/shard.gguf".sha256}"
  # A metadata-only revision must reuse verified Hub blobs without a transfer.
  sed "s@/splash-test-models@$TMPDIR/models@g" ${lib.getExe nextRevision} > sync-next
  bash sync-next
  test "$TMPDIR/models${lib.removePrefix "/splash-test-models" nextRevision.modelPath}/shard.gguf" -ef "$blob"
  test "$(wc -l < "$TMPDIR/downloads")" -eq 9
  rm "$TMPDIR/resume"
  unlink "$blob"
  bash sync
  test "$(cat "$blob")" = 12345
  unlink "$target/shard.gguf"
  unlink "$blob"
  # A different selection can still share this published target revision.
  sed "s@/splash-test-models@$TMPDIR/models@g" ${lib.getExe syncTextOnly} > sync-text
  touch "$TMPDIR/bad-target"
  if bash sync-text; then exit 1; fi
  test ! -e "$target/shard.gguf"
  rm "$TMPDIR/bad-target"
  bash sync
  test "$(cat "$target/shard.gguf")" = 12345
  test "$(readlink -f "$target/shard.gguf")" = "$blob"
  printf 'wrong' > "$target/reusable.gguf"
  bash sync
  test "$(cat "$target/reusable.gguf")" = 67890
  test ! -L "$target/reusable.gguf"
  count=$(wc -l < "$TMPDIR/downloads")
  mv "$TMPDIR/models" "$TMPDIR/moved"
  sed "s@/splash-test-models@$TMPDIR/moved@g" ${lib.getExe sync} > sync
  target="$TMPDIR/moved${lib.removePrefix "/splash-test-models" sync.modelPath}"
  bash sync
  test "$(cat "$target/shard.gguf")" = 12345
  test "$(wc -l < "$TMPDIR/downloads")" -eq "$count"
  repo="$TMPDIR/moved/hub/models--test--model"
  mv "$repo/blobs" "$repo/weights"
  ln -s weights "$repo/blobs"
  unlink "$target/shard.gguf"
  expect_sync_failure "Unexpected blob directory link must fail before transfer"
  test "$(wc -l < "$TMPDIR/downloads")" -eq "$count"
  unlink "$repo/blobs"
  # Fail after transfer, then reuse the completed stage on retry.
  touch "$repo/blobs"
  expect_sync_failure "Expected blocked blob directory to prevent publication"
  unlink "$repo/blobs"
  mv "$repo/weights" "$repo/blobs"
  blocked="$repo/blobs/${fixture.target.files."Q4/shard.gguf".sha256}"
  unlink "$blocked"
  mkdir "$blocked"
  expect_sync_failure "Expected rename onto a directory to fail"
  rm "$TMPDIR/reused-stage"
  rmdir "$blocked"
  bash sync
  test -f "$TMPDIR/reused-stage"
  test "$(cat "$target/shard.gguf")" = 12345
  count=$(wc -l < "$TMPDIR/downloads")
  printf 'other' > "$TMPDIR/unrelated"
  ln -sfT "$TMPDIR/unrelated" "$target/shard.gguf"
  expect_sync_failure "Unexpected link target must not be overwritten"
  test "$(cat "$TMPDIR/unrelated")" = other
  test "$(wc -l < "$TMPDIR/downloads")" -eq "$count"
  touch "$out"
''

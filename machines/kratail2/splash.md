# Local inference on kratail2

The primary user's `org.nixos.splash` LaunchAgent runs the official Apple Silicon runtime directly. Splash 1.8.0 requires macOS 26.4 or newer. A loopback Caddy listener forwards inference routes to Splash and keeps control endpoints such as `/status` and `/v1/memory/release` local. The existing tagged `tailscale-kradalby` instance advertises `svc:ollama` through the policy in `kradalby/infrastructure`. Tailscale terminates TLS on port 443 and forwards to loopback. Port 80 stays available for existing clients. The API requires no credentials.

| Client                    | API base URL                     |
| ------------------------- | -------------------------------- |
| Mac                       | `http://127.0.0.1:11434/v1`      |
| Authorised tailnet device | `https://ollama.dalby.ts.net/v1` |

- Model ID `unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M`
- Target `3260a77d6f04ad2a5b227b1915b6a1d148140fad`, draft `incoai/Qwen4-35B-A3B-DFlash2` at `c5a9152602aa9af9165e518f1df3aa09688217fe`. The manifest selects both GGUF shards, including the n-gram table, and the draft config and weights.
- Initial settings are 128K context, two parallel generations, int8 KV, persistent SSD cache capped at 64 GiB and resident weights. The 48 GiB Metal allocation ceiling leaves headroom for the always-on 48 GiB Rosetta builder and macOS. Splash's Metal ceiling excludes other process memory. Measure memory pressure and swap before increasing it.

## First cutover

Run on `kratail2` as the logged-in primary user. Check `sw_vers`, available disk, the existing listener and `tailscale-kradalby serve status` first. The pinned downloads need about 36 GB. Check the stage port is free. Save `tailscale-kradalby serve get-config --all` and compare every named Service with the candidate declarations before removal. The existing Tailscale module replaces the named Services configuration as a unit. Reconcile any live-only entries before switching. Before removing anything, run `git-ready` in the same checkout you intend to activate. The `nh` wrapper requires clean, synced `main`. An unmerged checkout cannot activate unattended. An operator at the Mac may explicitly accept the wrapper's interactive break-glass prompt. Build the final closure with `nh darwin build . -H kratail2` before starting removal. Keep the existing service and its storage available until Splash passes on the alternate loopback port. If both runtimes would be loaded at once, wait for the old model to become idle and unload its weights before measuring Splash.

Build and prefetch from the candidate checkout without activating it. For the direct baseline, run the byte-identical upstream launcher inside the package on port `11436`, bypassing the Nix shim and LaunchAgent. Match the service model ID, snapshot paths, environment and serving settings. The alternate port and separate prefix cache let the baseline run independently. Start both runs with an empty prefix cache for the cold comparison.

```bash
stage=$(mktemp -d "${TMPDIR:-/tmp}/splash-stage.XXXXXXXX")
host=.#darwinConfigurations.kratail2.config.services.splash
runtime_out=$(nix build --no-link --print-out-paths .#packages.aarch64-darwin.splash)
sync_out=$(nix build --no-link --print-out-paths "$host.model.sync")
"$sync_out/bin/splash-model-sync"

settings=$(nix eval --json "$host" --apply 'cfg: {
  inherit (cfg.model) id targetPath draftPath;
  inherit (cfg) stateDir maxMemory maxContext concurrency maxCacheDisk idleRelease;
}')
model=$(jq -er .id <<< "$settings")
runtime_dir="$runtime_out/libexec/splash"
/usr/bin/env -u SPLASH_API_KEY PATH=/usr/bin:/bin PYTHONDONTWRITEBYTECODE=1 \
  SPLASH_DATA_DIR="$(jq -er .stateDir <<< "$settings")" \
  "$runtime_dir/python/bin/python3" -s -u "$runtime_dir/install/launcher.py" \
  serve --offline --language-only --no-webui \
  --host 127.0.0.1 --port 11436 --model "$model" \
  --model-dir "$(jq -er .targetPath <<< "$settings")" \
  --draft-model "$(jq -er .draftPath <<< "$settings")" \
  --max-memory "$(jq -er .maxMemory <<< "$settings")" \
  --max-context "$(jq -er .maxContext <<< "$settings")" \
  --max-concurrent-requests "$(jq -er .concurrency <<< "$settings")" \
  --max-cache-disk "$(jq -er .maxCacheDisk <<< "$settings")" \
  --idle-release "$(jq -er .idleRelease <<< "$settings")" \
  --kv-format int8 --persistent-cache --cache-dir "$stage/prefix-cache"
```

In another terminal, time readiness through the first successful generation and run the [probe below](#verification). Record the baseline, then stop the foreground Splash server with Control-C. If staging fails, stop there. The old service and VIP still own their original ports.

1. Record `readlink /run/current-system` and `nix-env -p /nix/var/nix/profiles/system --list-generations`. Record the Ollama installation, model paths, launch jobs and login items. Inspect and back up any unique adapters, datasets, conversations and other irreplaceable state. Preserve the old app or its installer for rollback.
2. Before activating the replacement, run `brew uninstall --cask ollama-app` **without `--zap`** if Brew tracks the cask. Confirm `brew list --cask ollama-app` no longer finds it. Normal dotfiles activation uses Brew zap for undeclared casks. This cask's zap would trash `~/.ollama` and `~/Library/Application Support/Ollama`, including any unique files there. Keep all old data in place through local and remote proof. Inspect for obsolete Ollama formula packages or services separately, including their uninstall behavior, before switching.
3. Activate the replacement with `nh darwin switch . -H kratail2` from the Mac. Confirm the old `ollama`, `ollama-models` and `ollama-proxy` launch jobs are unloaded and Splash answers on the declared ports. Run the local and remote probes before deleting any old data.
4. After proof, remove only identified obsolete downloaded weights, caches, the temporary stage prefix cache and leftover autostart items. Compare `du -sk` before and after for the exact paths. Recheck listeners and `brew services list`. Preserve unique state and any files used by other software. Keep this one-time cleanup out of Nix activation.

### Cutover rollback

If cutover fails after Brew removal, reinstall the preserved Ollama app at `/Applications/Ollama.app` or run `brew install --cask ollama-app`. Stop any GUI Ollama process so the old LaunchAgent can own the listener. Copy the exact Nix store path recorded before cutover into `previous_system`, then run `nh darwin switch "$previous_system"` from an eligible checkout. The `nh` gate still applies. Confirm real generation on the prior endpoint with the retained model files.

## Operations

```sh
splash-model-sync
launchctl print "gui/$(id -u)/org.nixos.splash"
launchctl kickstart "gui/$(id -u)/org.nixos.splash"
launchctl bootout "gui/$(id -u)/org.nixos.splash"
launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/org.nixos.splash.plist"
tail -f "$HOME/Library/Application Support/Splash Service/splash.log"
```

Start with `kickstart` when the job is loaded, or `bootstrap` after `bootout`. The proxy logs to `proxy.log` in the service state directory. Normal Nix activation reloads the jobs when their declarations change.

### Updates and model storage

Update the runtime with `tack update splash`. Review the release CLI and packaging notes and build `.#packages.aarch64-darwin.splash` on the Mac.

For a model update, edit [the manifest](../../modules/splash/models-manifest.nix). Pin compatible target and draft commits by full revision. For each selected filename, record `bytes` and the lowercase content `sha256` at that revision. Use the Hub's LFS SHA-256 for large files where available. Hash other files from their pinned bytes with `shasum -a 256` and measure with `wc -c`. Build the new host's `config.services.splash.model.sync` and run it as the primary user before switching, as in the staging commands above.

`splash-model-sync` first checks the service-owned store. For missing files it looks for the same revision and filename in the user's Hugging Face cache, respecting `HF_HUB_CACHE`, `HF_HOME` and `XDG_CACHE_HOME`. On macOS, it requests an APFS clone into private staging with `cp -c`. It verifies the staged bytes and SHA-256 before importing the private file. The service owns that copy independently of the source cache.

Cache misses download through Hugging Face over HTTP. Keep partial files in place and rerun sync to resume an interrupted transfer using HTTP Range. Each verified file records its expected digest and a fingerprint of its size, device, inode and modification time. A matching fingerprint skips rehashing on later starts. A changed fingerprint requires a fresh hash. `HF_HUB_OFFLINE=1 splash-model-sync` checks that the complete snapshots can be provisioned locally. Splash itself starts offline from the published target and draft paths.

Keep the previous snapshot until the new generation passes. Prune only explicit retired revisions and their unused blobs in the service-owned cache. Revisions may share blobs with other snapshots. Splash-to-Splash rollback uses the previous Nix generation and its retained snapshots.

## Clients

OpenCode uses `splash/unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M` in the shared config. Existing writable configs are seeded once. Use `opencode-diff` to inspect the proposed change, then merge the `providers.splash` entry from `~/.config/opencode/opencode.json.nix` into the live config and replace the old `ollama` provider and model selection. Use `opencode-reset` only if you intend to replace all local edits. For local-only clients, set the base URL to the Mac's loopback URL. An SDK that requires an `api_key` argument can use `local`.

Set the base URL and model before running either example.

```bash
base=http://127.0.0.1:11434/v1
model=unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M
```

Streaming coding request

```bash
jq -n --arg model "$model" '{
  $model,
  stream: true,
  max_tokens: 2048,
  messages: [{role:"user", content:"Write a Go worker pool that cancels on first error and preserves input order. Include a regression test."}]
}' | curl --fail-with-body --no-buffer -sS "$base/chat/completions" \
  -H 'Content-Type: application/json' --data-binary @-
```

Structured decision with server-side schema enforcement and a client-side check

```bash
curl --fail-with-body -sS "$base/chat/completions" \
  -H 'Content-Type: application/json' --data-binary @- <<JSON | jq -e '
    .choices[0] | select(.finish_reason == "stop") | .message.content | fromjson
    | select(keys == ["explanation", "rule_ids", "verdict"])
    | select(.verdict == "pass" or .verdict == "fail" or .verdict == "needs_review")
    | select((.rule_ids | type) == "array" and all(.rule_ids[]; . == "R1"))
    | select((.explanation | type) == "string" and (.explanation | length) > 0 and (.explanation | length) <= 200)'
{
  "model": "$model",
  "enable_thinking": false,
  "temperature": 0,
  "max_tokens": 256,
  "messages": [{"role": "user", "content": "Rule R1 requires imperative commit subjects. Review the subject 'fixed empty results'. Return a verdict, applicable rule IDs, and a short explanation."}],
  "response_format": {
    "type": "json_schema",
    "json_schema": {
      "name": "review",
      "strict": true,
      "schema": {
        "type": "object",
        "properties": {
          "verdict": {"enum": ["pass", "fail", "needs_review"]},
          "rule_ids": {"type": "array", "items": {"enum": ["R1"]}},
          "explanation": {"type": "string", "minLength": 1, "maxLength": 200}
        },
        "required": ["verdict", "rule_ids", "explanation"],
        "additionalProperties": false
      }
    }
  }
}
JSON
```

Send a complete diff as request content. To preflight a large input, send the same messages to `/v1/chat/completions/count_tokens` and leave room for the planned output. Treat HTTP 400 `context_length_exceeded` and a `length` finish reason as incomplete checks. Split the review explicitly if needed.

## Verification

Run the probe with Python 3.11 or newer. It checks streaming coding output, cache reuse, a tool call, two parallel streams, strict JSON output and oversized-input rejection. It reports per-request timing. Use the same model, settings, request sequence and cache conditions for the direct process and LaunchAgent. Record cold readiness separately, and inspect local `/status`, logs, `memory_pressure` and `sysctl vm.swapusage` for the memory plan, Metal and active DFlash2 acceptance. Restart with the provisioner in Hugging Face offline mode, then repeat generation. Verify completed downloads are reused across a normal switch.

```sh
model=unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M
python3 machines/kratail2/check-splash.py http://127.0.0.1:11436 "$model"
python3 machines/kratail2/check-splash.py http://127.0.0.1:11434 "$model"
# Run on a separate authorised tailnet node after switching.
python3 machines/kratail2/check-splash.py https://ollama.dalby.ts.net "$model"
```

On the remote node, confirm `GET /status` returns 404 while the credential-free probe succeeds. Verify the HTTPS handshake and model discovery with `curl --fail-with-body --max-time 10 https://ollama.dalby.ts.net/v1/models`. Record the TLS and HTTP results. Compare `tailscale-kradalby serve get-config --all` and Serve status to the pre-cutover captures. At implementation time `kratail2` was offline. Live deployment, generation benchmarks, remote proof and cleanup await access to the Mac.

### Q4 and Q8 trial

Evaluate Q8 in a dedicated subdirectory of the staging area. Budget 59,993,231,392 bytes for these two files in addition to the Q4 snapshot and cache. Use Hugging Face's `hf` CLI with the same target commit.

```bash
hf download unsloth/Qwen4-35B-A3B-GGUF \
  Q8_0/Qwen4-35B-A3B-Q8_0-00001-of-00002.gguf \
  Q8_0/Qwen4-35B-A3B-Q8_0-00002-of-00002.gguf \
  --revision 3260a77d6f04ad2a5b227b1915b6a1d148140fad \
  --local-dir "$stage/q8-model"
```

Verify the shard sizes are `38,232,743,776` and `21,760,487,616` bytes. Repeat the direct baseline with `--model unsloth/Qwen4-35B-A3B-GGUF:Q8_0`, `--model-dir "$stage/q8-model/Q8_0"` and its own empty prefix cache. Keep the pinned draft, request parameters, memory limit, KV format and other settings fixed. Stop the server between runs. Run each generated patch and its test against the same fixture, and compare the strict structured decision against the expected result. Record TTFT, decode rate, cache behavior, memory pressure and swap. Record any startup refusal or expert streaming under the fixed budget. Remove the trial download after evaluation. If KV capacity warrants another trial, hold the chosen target quantisation and all other settings fixed and compare `--kv-format int8` against `--kv-format nvfp4` separately.

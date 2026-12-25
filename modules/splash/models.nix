{
  pkgs,
  modelDir,
  manifest ? import ./models-manifest.nix,
  hubPackage ? pkgs.python3Packages.huggingface-hub,
}:
let
  inherit (pkgs) lib;
  inherit (lib) escapeShellArgs escapeShellArg;
  inherit (manifest) target draft;
  projector = target.projector or null;

  cache = "${modelDir}/hub";
  snapshotFor =
    source:
    "${cache}/models--${lib.replaceStrings [ "/" ] [ "--" ] source.repo}/snapshots/${source.revision}";
  sourceDir = source: "${snapshotFor source}/${source.subdir}";
  selection = builtins.hashString "sha256" (builtins.toJSON { inherit target draft; });
  published = "${modelDir}/snapshots/${selection}";
  copy = if pkgs.stdenv.hostPlatform.isDarwin then "/bin/cp -c" else "cp --reflink=auto";

  syncSource =
    source:
    assert builtins.match "[0-9a-f]{40}" source.revision != null;
    assert source.files != { };
    lib.concatStringsSep "\n" (
      lib.mapAttrsToList (
        file:
        { bytes, sha256 }:
        assert lib.isInt bytes && bytes > 0;
        assert builtins.match "[0-9a-f]{64}" sha256 != null;
        "sync_file "
        + escapeShellArgs [
          source.repo
          source.revision
          (snapshotFor source)
          file
          (toString bytes)
          sha256
        ]
      ) source.files
    );
in
assert lib.hasPrefix "/" modelDir;
assert projector == null || builtins.hasAttr projector target.files;
pkgs.writeShellApplication {
  name = "splash-model-sync";
  runtimeInputs = [
    hubPackage
    pkgs.coreutils
    pkgs.flock
  ];
  passthru = {
    modelId = manifest.id;
    modelPath = "${published}/target";
    draftPath = "${published}/draft";
    projectorPath = if projector == null then null else "${published}/mmproj.gguf";
  };
  text = ''
    umask 077
    # HTTP resumes at the saved byte offset after an interrupted transfer.
    export HF_HUB_DISABLE_XET=1
    export HF_HUB_DISABLE_UPDATE_CHECK=1
    cache=${escapeShellArg cache}
    shared_cache="''${HF_HUB_CACHE:-''${HF_HOME:-''${XDG_CACHE_HOME:-''${HOME:-}/.cache}/huggingface}/hub}"
    verified=${escapeShellArg "${modelDir}/verified"}
    published=${escapeShellArg published}
    target=${escapeShellArg (sourceDir target)}
    draft=${escapeShellArg (sourceDir draft)}
    projector=${escapeShellArg (if projector == null then "" else "${snapshotFor target}/${projector}")}

    mkdir -p -- ${escapeShellArg modelDir}
    exec {lock_fd}>>${escapeShellArg "${modelDir}/.sync.lock"}
    flock "$lock_fd"

    # Only a confirmed size or digest mismatch (status 2) invalidates staged data.
    file_stamp() {
      local stamp
      [[ -f "$1" ]] || return 1
      stamp=$(TZ=UTC0 stat -Lc '%s:%d:%i:%y|%z' -- "$1") || return 1
      [[ "$stamp" == "$2:"* ]] || return 2
      printf '%s\n' "$stamp"
    }

    check_sha256() {
      local digest
      digest=$(sha256sum < "$1") || return 1
      [[ "''${digest%% *}" == "$2" ]] || return 2
    }

    record_verification() {
      local record=$1 stamp=$2 sha256=$3 stage
      # A failed record write must never invalidate a verified weight.
      if ! (
        mkdir -p -- "$(dirname -- "$record")" &&
        stage=$(mktemp -- "$record.XXXXXXXX") &&
        trap 'rm -f -- "$stage"' EXIT &&
        printf '%s %s\n' "$sha256" "$stamp" > "$stage" &&
        mv -T -- "$stage" "$record"
      ); then
        printf 'Could not save model verification record: %s\n' "$record" >&2
      fi
    }

    verify_file() {
      local path=$1 bytes=$2 sha256=$3 record=$4 stamp
      stamp=$(file_stamp "$path" "$bytes") || return 1
      if [[ -f "$record" && "$(< "$record")" == "$sha256 $stamp" ]]; then
        return
      fi
      check_sha256 "$path" "$sha256" || return 1
      [[ "$(file_stamp "$path" "$bytes")" == "$stamp" ]] || return 1
      record_verification "$record" "$stamp" "$sha256"
    }

    publish_file() {
      local candidate=$1 path=$2 bytes=$3 sha256=$4 record=$5 stamp published_stamp
      stamp=$(file_stamp "$candidate" "$bytes") || return
      check_sha256 "$candidate" "$sha256" || return
      mv --no-copy -T -- "$candidate" "$path" || return 1
      # Renaming changes ctime, so compare the rest against the staged file.
      published_stamp=$(file_stamp "$path" "$bytes") || return 1
      [[ "''${published_stamp%|*}" == "''${stamp%|*}" ]] || return 1
      record_verification "$record" "$published_stamp" "$sha256"
    }

    import_cached_file() (
      local path=$1 bytes=$2 sha256=$3 record=$4 candidate stage
      candidate="$shared_cache/''${path#"$cache/"}"
      file_stamp "$candidate" "$bytes" >/dev/null || return 1
      candidate=$(realpath -e -- "$candidate") || return 1

      mkdir -p -- "$(dirname -- "$path")" || return 1
      stage=$(mktemp -d -- "$path.import.XXXXXXXX") || return 1
      trap 'rm -f -- "$stage/file"; rmdir -- "$stage"' EXIT

      # Verify the private copy before publishing it, even if the source changes.
      ${copy} -- "$candidate" "$stage/file" || return 1
      publish_file "$stage/file" "$path" "$bytes" "$sha256" "$record"
    )

    sync_file() (
      local repo=$1 revision=$2 snapshot=$3 file=$4 bytes=$5 sha256=$6
      local path="$snapshot/$file"
      local record="$verified/''${path#"$cache/"}"
      if verify_file "$path" "$bytes" "$sha256" "$record"; then
        return
      fi
      local repo_dir="''${snapshot%/snapshots/*}"
      if [[ -L "$repo_dir" || -L "$repo_dir/blobs" ]] ||
         [[ -L "$path" && "$(dirname -- "$(realpath -m -- "$path")")" != "$(realpath -m -- "$repo_dir/blobs")" ]]; then
        printf 'Unexpected model link: %s\n' "$path" >&2
        return 1
      fi
      if [[ ! -e "$path" && ! -L "$path" ]]; then
        # Hub LFS blobs survive revision changes that leave the weights unchanged.
        local blob="$repo_dir/blobs/$sha256"
        if [[ ! -L "$blob" ]] &&
           verify_file "$blob" "$bytes" "$sha256" "$record"; then
          mkdir -p -- "$(dirname -- "$path")"
          ln -srT -- "$blob" "$path"
          return
        fi
        if import_cached_file "$path" "$bytes" "$sha256" "$record"; then return; fi
      fi

      if [[ -e "$path" && ! -f "$path" && ! -L "$path" ]]; then
        printf 'Expected a model file at %s\n' "$path" >&2
        return 1
      fi
      # Other selections may already publish this revision, even when the file is absent.
      # Keep partial transfers across retries. The sync lock gives this file one writer.
      local stage="$cache/.repair/$sha256" staged candidate dest="$path"
      mkdir -p -- "$stage"
      touch -- "$stage"
      hf download "$repo" "$file" --revision "$revision" --cache-dir "$stage"
      staged="$stage/''${path#"$cache/"}"
      candidate=$(realpath -e -- "$staged")
      if [[ -L "$staged" && ( -L "$path" || ! -e "$path" ) ]]; then
        # Only replace the Hub blob named by the fresh snapshot, never an arbitrary link target.
        dest="$repo_dir/blobs/''${candidate##*/}"
        if [[ -L "$dest" ]] ||
           [[ "$candidate" != "$(realpath -m -- "$stage/''${dest#"$cache/"}")" ]] ||
           [[ -L "$path" && "$(realpath -m -- "$path")" != "$(realpath -m -- "$dest")" ]]; then
          printf 'Unexpected model link: %s\n' "$path" >&2
          return 1
        fi
      fi
      mkdir -p -- "$(dirname -- "$dest")"
      publish_file "$candidate" "$dest" "$bytes" "$sha256" "$record" || {
        if [[ $? == 2 ]]; then rm -rf -- "$stage"; fi
        printf 'Model verification or publication failed for %s\n' "$file" >&2
        return 1
      }
      if [[ "$dest" != "$path" && ! -L "$path" ]]; then
        mkdir -p -- "$(dirname -- "$path")"
        ln -srT -- "$dest" "$path"
      fi
      rm -rf -- "$stage"
    )

    ${syncSource target}
    ${syncSource draft}
    # Keep interrupted downloads across rollbacks, but bound abandoned cache use.
    for partial in "$cache/.repair/"*; do
      [[ -d "$partial" && ! -L "$partial" && ''${partial##*/} =~ ^[0-9a-f]{64}$ ]] || continue
      last_attempt=$(stat -c %Y -- "$partial") || continue
      if (( EPOCHSECONDS - last_attempt > 7 * 86400 )); then
        rm -rf -- "$partial"
      fi
    done

    link_model() {
      if [[ -L "$2" ]]; then
        [[ "$1" -ef "$2" ]] || ln -sfT -- "$1" "$2"
      else
        ln -sT -- "$1" "$2"
      fi
    }

    publish_links() {
      link_model "$target" "$1/target"
      link_model "$draft" "$1/draft"
      if [[ -n "$projector" ]]; then
        link_model "$projector" "$1/mmproj.gguf"
      fi
    }

    if [[ -L "$published" || ( -e "$published" && ! -d "$published" ) ]]; then
      printf 'Expected a model snapshot directory at %s\n' "$published" >&2
      exit 1
    fi
    if [[ -d "$published" ]]; then
      publish_links "$published"
      exit 0
    fi

    # Publish the model paths together, after every pinned file is complete.
    mkdir -p -- "$(dirname -- "$published")"
    stage=$(mktemp -d -- "$published.XXXXXXXX")
    trap 'if [[ -d "$stage" ]]; then rm -f -- "$stage/target" "$stage/draft" "$stage/mmproj.gguf"; rmdir -- "$stage"; fi' EXIT
    publish_links "$stage"
    mv -T -- "$stage" "$published"
  '';
}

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
pkgs.writeShellApplication {
  name = "splash-model-sync";
  runtimeInputs = [
    hubPackage
    pkgs.coreutils
  ];
  passthru = {
    modelId = manifest.id;
    modelPath = "${published}/target";
    draftPath = "${published}/draft";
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

    file_stamp() {
      local stamp
      [[ -f "$1" ]] || return 1
      stamp=$(TZ=UTC0 stat -Lc '%s:%d:%i:%y|%z' -- "$1") || return 1
      [[ "$stamp" == "$2:"* ]] || return 1
      printf '%s\n' "$stamp"
    }

    check_sha256() {
      local digest
      digest=$(sha256sum < "$1") || return 1
      [[ "''${digest%% *}" == "$2" ]]
    }

    record_verification() (
      local record=$1 stamp=$2 sha256=$3 stage
      mkdir -p -- "$(dirname -- "$record")" || return 1
      stage=$(mktemp -- "$record.XXXXXXXX") || return 1
      trap 'rm -f -- "$stage"' EXIT
      printf '%s %s\n' "$sha256" "$stamp" > "$stage" || return 1
      mv -T -- "$stage" "$record"
    )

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

    import_cached_file() (
      local path=$1 bytes=$2 sha256=$3 record=$4 candidate stage stamp published_stamp
      candidate="$shared_cache/''${path#"$cache/"}"
      file_stamp "$candidate" "$bytes" >/dev/null || return 1
      candidate=$(realpath -e -- "$candidate") || return 1

      mkdir -p -- "$(dirname -- "$path")" || return 1
      stage=$(mktemp -d -- "$path.import.XXXXXXXX") || return 1
      trap 'rm -f -- "$stage/file"; rmdir -- "$stage"' EXIT

      # Verify the private copy before publishing it, even if the source changes.
      ${copy} -- "$candidate" "$stage/file" || return 1
      stamp=$(file_stamp "$stage/file" "$bytes") || return 1
      check_sha256 "$stage/file" "$sha256" || return 1
      mv -T -- "$stage/file" "$path" || return 1
      # Renaming changes ctime, so compare the rest against the staged file.
      published_stamp=$(file_stamp "$path" "$bytes") || return 1
      [[ "''${published_stamp%|*}" == "''${stamp%|*}" ]] || return 1
      record_verification "$record" "$published_stamp" "$sha256"
    )

    sync_file() {
      local repo=$1 revision=$2 snapshot=$3 file=$4 bytes=$5 sha256=$6
      local path="$snapshot/$file"
      local record="$verified/''${path#"$cache/"}"
      if verify_file "$path" "$bytes" "$sha256" "$record"; then
        return
      fi
      if [[ ! -e "$path" ]] && import_cached_file "$path" "$bytes" "$sha256" "$record"; then
        return
      fi

      local repair=()
      if [[ -e "$path" ]]; then
        repair=(--force-download)
      fi
      hf download "$repo" "$file" --revision "$revision" --cache-dir "$cache" "''${repair[@]}"
      if ! verify_file "$path" "$bytes" "$sha256" "$record"; then
        printf 'Model file %s failed verification at %s (%s)\n' "$file" "$revision" "$repo" >&2
        return 1
      fi
    }

    ${syncSource target}
    ${syncSource draft}

    linked() {
      [[ "$published/target" -ef "$target" && "$published/draft" -ef "$draft" ]]
    }
    if linked; then
      exit 0
    fi

    # Publish both paths together, after every pinned file is complete.
    mkdir -p -- "$(dirname -- "$published")"
    stage=$(mktemp -d -- "$published.XXXXXXXX")
    trap 'if [[ -d "$stage" ]]; then rm -f -- "$stage/target" "$stage/draft"; rmdir -- "$stage"; fi' EXIT
    ln -s -- "$target" "$stage/target"
    ln -s -- "$draft" "$stage/draft"
    mv -T --update=none -- "$stage" "$published"
    linked
  '';
}

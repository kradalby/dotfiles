"""Retire unchanged user entries from the previous Home Manager generation."""

import argparse
import json
import os
import stat
import sys
import tempfile
from collections.abc import MutableMapping
from pathlib import Path
from typing import cast

import tomlkit

type Mapping = MutableMapping[str, object]


def replace(path: Path, text: str) -> None:
    path = path.resolve(strict=True)
    fd, tmp = tempfile.mkstemp(dir=path.parent)
    try:
        with os.fdopen(fd, "w") as file:
            file.write(text)
        os.chmod(tmp, stat.S_IMODE(path.stat().st_mode))
        os.replace(tmp, path)
    finally:
        Path(tmp).unlink(missing_ok=True)


def table(value: object) -> Mapping:
    if not isinstance(value, MutableMapping):
        raise ValueError("expected an object")
    return cast(Mapping, value)


def read(path: Path) -> Mapping:
    return table(json.loads(path.read_text())) if path.is_file() else {}


def retire(target: Mapping, seed: Mapping) -> None:
    # Preserve overrides even inside a table shared with managed defaults.
    for key, value in seed.items():
        if key not in target:
            continue
        if target[key] == value:
            del target[key]
        elif isinstance(value, MutableMapping) and isinstance(target[key], MutableMapping):
            retire(table(target[key]), cast(Mapping, value))


def migrate_codex(path: Path, seed: Path, snapshot: Mapping) -> None:
    if not path.is_file():
        return
    original = path.read_text()
    config = tomlkit.parse(original)
    if seed.is_file():
        retire(table(config), table(tomlkit.parse(seed.read_text())))
    for name, entry in snapshot.items():
        # Removing a table invalidates tomlkit proxies for interleaved sections.
        servers = table(table(config).get("mcp_servers", {}))
        if name not in servers:
            continue
        expected = table(entry)
        live = dict(table(servers[name]))
        # Codex omits empty stdio args when serializing the macOS command.
        if "command" in expected and expected.get("args") == []:
            live.setdefault("args", [])
        if live == expected:
            del servers[name]
    if config.as_string() != original:
        replace(path, config.as_string())


def retire_hooks(document: Mapping, seed: Mapping) -> None:
    hooks = table(document.get("hooks", {}))
    for event, previous in table(seed.get("hooks", {})).items():
        groups = hooks.get(event, [])
        if not isinstance(previous, list) or not isinstance(groups, list):
            raise ValueError("expected hook groups")
        for group in cast(list[Mapping], groups).copy():
            for old in cast(list[Mapping], previous):
                if group.get("matcher") != old.get("matcher"):
                    continue
                handlers = cast(list[object], group.get("hooks", []))
                managed = cast(list[object], old.get("hooks", []))
                kept = [hook for hook in handlers if hook not in managed]
                if kept != handlers:
                    if kept:
                        group["hooks"] = kept
                    else:
                        cast(list[Mapping], groups).remove(group)
                        break


def migrate_json(path: Path, seed: Path | None, tracker: Path | None, servers: Mapping) -> bool:
    if not path.is_file():
        if tracker and not path.exists():
            tracker.unlink(missing_ok=True)
        return True
    try:
        document = read(path)
        before = json.dumps(document)
        if seed and seed.is_file():
            previous = read(seed)
            retire_hooks(document, previous)
            previous.pop("hooks", None)
            if path.name != "settings.json":
                retire(document, previous)
        if tracker and tracker.is_file():
            names: list[str] = json.loads(tracker.read_text())
            if tracker.name == "claude.json":
                live = table(document.get("mcpServers", {}))
            else:
                live = table(table(document.get("mcp", {})).get("servers", {}))
            for name in names:
                if name in servers and live.get(name) == servers[name]:
                    del live[name]
        if json.dumps(document) != before:
            replace(path, json.dumps(document, indent=2) + "\n")
    except (ValueError, TypeError, AttributeError) as error:
        # OpenCode accepts JSONC. Never discard comments by reserializing it.
        print(f"Skipping {path}: {error}", file=sys.stderr)
        return False
    if tracker:
        tracker.unlink(missing_ok=True)
    return True


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("home", "state", "previous", "servers"):
        parser.add_argument(name, type=Path)
    for client in ("claude", "codex", "opencode"):
        parser.add_argument(f"--{client}", action="store_true")
    args = parser.parse_args()
    home: Path = args.home
    state: Path = args.state
    old: Path = args.previous
    snapshot = state / "codex.json"
    data: object = json.loads(snapshot.read_text()) if snapshot.is_file() else {}
    # Early generations tracked names alone, which cannot identify user edits.
    previous: Mapping = cast(Mapping, data) if isinstance(data, dict) else {}
    current = read(args.servers)
    # Claude and OpenCode tracked names only. Codex recorded the old commands too.
    current.update(previous)
    claude: Mapping = {}
    opencode: Mapping = {}
    for name, value in current.items():
        entry = table(value)
        if "url" in entry:
            claude[name] = {"type": "http", "url": entry["url"]}
            opencode[name] = {"type": "remote", "url": entry["url"]}
        else:
            command = entry["command"]
            argv = cast(list[str], entry.get("args", []))
            claude[name] = {"type": "stdio", "command": command, "args": argv}
            opencode[name] = {"type": "local", "command": [command, *argv]}

    complete = True
    if args.claude:
        complete = migrate_json(home / ".claude.json", None, state / "claude.json", claude)
        migrate_json(home / ".claude/settings.json", old / ".claude/settings.json.nix", None, {})
    if args.opencode:
        config = ".config/opencode/opencode.json"
        complete &= migrate_json(
            home / config, old / (config + ".nix"), state / "opencode.json", opencode
        )
    if args.codex:
        migrate_json(home / ".codex/hooks.json", old / ".codex/hooks.json.nix", None, {})
        migrate_codex(home / ".codex/config.toml", old / ".codex/config.toml.nix", previous)
        if complete:
            snapshot.unlink(missing_ok=True)


if __name__ == "__main__":
    main()

"""Retire user entries that would shadow or duplicate the system layer."""

import json
import os
import stat
import sys
import tempfile
from pathlib import Path
from typing import NotRequired, TypedDict, cast

import tomlkit
from tomlkit.items import Table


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


def migrate_servers(path: Path, state: Path) -> None:
    if not state.is_file():
        return
    previous = cast(object, json.loads(state.read_text()))
    # Early generations tracked names alone, which cannot identify user edits.
    if path.is_file() and isinstance(previous, dict):
        config = tomlkit.parse(path.read_text())
        if "mcp_servers" in config and isinstance(servers := config["mcp_servers"], Table):
            changed = False
            for name, entry in cast(dict[str, object], previous).items():
                if name in servers and servers[name] == entry:
                    del servers[name]
                    changed = True
            if changed:
                replace(path, config.as_string())
    state.unlink()


def migrate_hooks(path: Path, reference: Path) -> None:
    if not path.is_file() or not reference.is_file():
        return
    document = json.loads(path.read_text())
    groups = document.get("hooks", {}).get("SessionStart", [])
    previous = json.loads(reference.read_text())["hooks"]["SessionStart"]
    changed = False
    for group in groups.copy():
        for old in previous:
            if group.get("matcher") != old.get("matcher"):
                continue
            handlers = group.get("hooks", [])
            kept = [hook for hook in handlers if hook not in old["hooks"]]
            if kept != handlers:
                changed = True
                if kept:
                    group["hooks"] = kept
                else:
                    groups.remove(group)
    if changed:
        replace(path, json.dumps(document, indent=2) + "\n")


class Remote(TypedDict):
    url: str


class Local(TypedDict):
    command: str
    args: NotRequired[list[str]]


def migrate_opencode(path: Path, state: Path, layer: Path) -> None:
    if not state.is_file() or not path.is_file():
        return
    names: list[str] = json.loads(state.read_text())
    document = json.loads(path.read_text())
    servers = document.get("mcp", {}).get("servers", {})
    current = json.loads(layer.read_text())["mcp"]["servers"]
    # OpenCode tracked names only. Codex recorded the same servers with their old paths.
    snapshot = state.with_name("codex.json")
    previous: dict[str, Remote | Local] | list[str] = (
        json.loads(snapshot.read_text()) if snapshot.is_file() else {}
    )
    changed = False
    for name in names:
        expected = current.get(name)
        if isinstance(previous, dict) and name in previous:
            entry = previous[name]
            if "url" in entry:
                expected = {"type": "remote", "url": entry["url"]}
            else:
                expected = {"type": "local", "command": [entry["command"], *entry.get("args", [])]}
        if expected is not None and servers.get(name) == expected:
            del servers[name]
            changed = True
    if changed:
        replace(path, json.dumps(document, indent=2) + "\n")
    state.unlink()


if __name__ == "__main__":
    home, state, layer, *references = map(Path, sys.argv[1:])
    migrate_opencode(home / ".config/opencode/opencode.json", state / "opencode.json", layer)
    if references:
        migrate_hooks(home / ".codex/hooks.json", references[0])
        migrate_servers(home / ".codex/config.toml", state / "codex.json")

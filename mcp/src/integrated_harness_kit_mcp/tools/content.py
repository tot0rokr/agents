"""scaffold / remove_content — create and delete harness content.

One pair of tools instead of eight `add_*`/`remove_*`, because the four kinds
differed only in which directory they wrote to. What they gain over the caller
writing the file itself is the part that is easy to get wrong: choosing between
the base repo and an overlay, refusing a name another overlay already supplies,
and re-linking or re-rendering afterwards.
"""

from __future__ import annotations

import re
import subprocess
from pathlib import Path

from .. import layout
from ._common import checkout_clone, need_repo

AGENTS_REL = "shared/AGENTS.md"

_NAME_RE = re.compile(r"^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}$")


def scaffold(
    kind: str,
    name: str,
    description: str = "",
    body: str = "",
    target: str = "base",
    repo_path: str | None = None,
) -> dict:
    """Create a skill, command, subagent, memory or instruction file.

    Args:
        kind: skills | commands | subagents | memory | instructions
        name: file or directory name, without extension.
        target: "base" for this repo, or "overlay:<alias>" for a private
                overlay. Environment-specific content belongs in an overlay —
                the base repo is public.

    An overlay target also adds the memory index line (for `kind="memory"`).
    A symlink-mode overlay gets the file under overlays/<alias>/ and is
    re-applied so it is linked into place; a checkout-mode overlay tracks its
    files where the tools read them, so the file is written there and staged in
    the overlay's repo (overlay.py file).

    An instruction file loads only once shared/AGENTS.md imports it. For the
    base, the import line is added and the artifacts re-rendered; for an
    overlay it is not, because AGENTS.md is public and would name the file.
    """
    repo_root, fail = need_repo(repo_path)
    if fail:
        return fail
    problem = _validate(kind, name)
    if problem:
        return problem

    alias, problem = _target_alias(repo_root, target)
    if problem:
        return problem

    effective_rel = _effective_rel(kind, name)
    existing = repo_root / effective_rel
    if existing.exists() or existing.is_symlink():
        return {
            "ok": False,
            "error": f"{effective_rel} already exists",
            "source": layout.provenance(repo_root, effective_rel),
        }

    checkout = bool(alias) and checkout_clone(repo_root, layout.overlay_root(repo_root, alias))
    if alias and not checkout:
        path = _overlay_path(repo_root, alias, kind, name)
    else:
        _, pattern = layout.CONTENT_KINDS[kind]
        # A skill is a directory with SKILL.md inside; everything else is a file.
        path = repo_root / effective_rel / "SKILL.md" if pattern is None else repo_root / effective_rel

    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(_template(kind, name, description, body))
    except OSError as exc:
        return {"ok": False, "error": f"cannot write {path}: {exc}"}

    result = {
        "ok": True,
        "kind": kind,
        "name": name,
        "path": str(path.relative_to(repo_root)),
        "target": f"overlay:{alias}" if alias else "base",
    }

    if alias and kind == "memory":
        result["index"] = _add_index_line(repo_root, alias, name, description)
    if checkout:
        # Stages it in the overlay, adds it to the exclude block and .ignore, renders.
        result["file"] = _overlay_script(repo_root, ["file", effective_rel, "--to", alias])
        result["ok"] = result["file"]["ok"]
    elif alias:
        result["apply"] = _apply_overlay(repo_root, alias)

    if kind == "instructions":
        if alias:
            result["import"] = {
                "added": False,
                "note": (
                    f"not loaded until {AGENTS_REL} has the line @instructions/{name}.md; "
                    "that file is public, so add it only if the name may be public"
                ),
            }
        else:
            result["import"] = _add_import(repo_root, name)
            if result["import"].get("added"):
                result["render"] = _render_artifacts(repo_root)
    return result


def remove_content(kind: str, name: str, repo_path: str | None = None) -> dict:
    """Delete content. Refuses anything an overlay owns — remove it there."""
    repo_root, fail = need_repo(repo_path)
    if fail:
        return fail
    problem = _validate(kind, name)
    if problem:
        return problem

    rel = _effective_rel(kind, name)
    path = repo_root / rel
    if not path.exists() and not path.is_symlink():
        return {"ok": False, "error": f"{rel} not found"}

    allowed, reason = layout.writable(repo_root, rel)
    if not allowed:
        return {"ok": False, "error": reason, "source": layout.provenance(repo_root, rel)}

    if path.is_dir() and not path.is_symlink():
        for child in sorted(path.rglob("*"), reverse=True):
            child.rmdir() if child.is_dir() else child.unlink()
        path.rmdir()
    else:
        path.unlink()
    result = {"ok": True, "kind": kind, "removed": rel}
    if kind == "instructions":
        result["import"] = _drop_import(repo_root, name)
        if result["import"].get("removed"):
            result["render"] = _render_artifacts(repo_root)
    return result


def _validate(kind: str, name: str) -> dict | None:
    if kind not in layout.CONTENT_KINDS:
        return {
            "ok": False,
            "error": f"unknown kind {kind!r}; expected one of {sorted(layout.CONTENT_KINDS)}",
        }
    if not _NAME_RE.match(name):
        return {"ok": False, "error": f"invalid name {name!r}"}
    return None


def _target_alias(repo_root: Path, target: str) -> tuple[str | None, dict | None]:
    if target == "base":
        return None, None
    if not target.startswith("overlay:"):
        return None, {"ok": False, "error": f"unknown target {target!r}"}
    alias = target.split(":", 1)[1]
    known = {entry.get("alias") for entry in layout.registered_overlays(repo_root)}
    if alias not in known:
        return None, {
            "ok": False,
            "error": f"no overlay registered as {alias!r}",
            "registered": sorted(a for a in known if a),
        }
    return alias, None


def _effective_rel(kind: str, name: str) -> str:
    directory, pattern = layout.CONTENT_KINDS[kind]
    return f"{directory}/{name}" if pattern is None else f"{directory}/{name}.md"


def _overlay_path(repo_root: Path, alias: str, kind: str, name: str) -> Path:
    sub = layout.OVERLAY_KINDS[kind]
    root = layout.overlay_root(repo_root, alias) / sub
    _, pattern = layout.CONTENT_KINDS[kind]
    return root / name / "SKILL.md" if pattern is None else root / f"{name}.md"


def _template(kind: str, name: str, description: str, body: str) -> str:
    body = body.rstrip() or "TODO"
    if kind == "skills":
        return f"---\nname: {name}\ndescription: {description.strip()}\n---\n\n{body}\n"
    if kind == "commands":
        return f"---\ndescription: {description.strip()}\n---\n\n{body}\n"
    if kind == "subagents":
        return f"---\nname: {name}\ndescription: {description.strip()}\n---\n\n{body}\n"
    if kind == "memory":
        return (
            f"---\nname: {name}\ndescription: {description.strip()}\n"
            f"metadata:\n  node_type: memory\n  type: project\n---\n\n{body}\n"
        )
    return f"# {name}\n\n{body}\n"


def _add_index_line(repo_root: Path, alias: str, name: str, description: str) -> dict:
    fragment = layout.overlay_root(repo_root, alias) / layout.MEMORY_INDEX_FRAGMENT
    line = f"- [{name}]({name}.md) — {description.strip()}"
    try:
        existing = fragment.read_text() if fragment.is_file() else ""
        if line in existing:
            return {"ok": True, "added": False, "path": str(fragment)}
        fragment.parent.mkdir(parents=True, exist_ok=True)
        prefix = "" if not existing or existing.endswith("\n") else "\n"
        fragment.write_text(existing + prefix + line + "\n")
    except OSError as exc:
        return {"ok": False, "error": str(exc)}
    return {"ok": True, "added": True, "path": str(fragment.relative_to(repo_root))}


def _apply_overlay(repo_root: Path, alias: str) -> dict:
    return _overlay_script(repo_root, ["install", alias])


def _overlay_script(repo_root: Path, args: list[str]) -> dict:
    script = repo_root / "scripts" / "overlay.py"
    if not script.is_file():
        return {"ok": False, "error": "this repo has no scripts/overlay.py"}
    try:
        proc = subprocess.run(
            ["python3", str(script), *args],
            cwd=str(repo_root),
            capture_output=True,
            text=True,
            timeout=60.0,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        return {"ok": False, "error": str(exc)}
    return {
        "ok": proc.returncode == 0,
        "stdout": proc.stdout[-2048:],
        "stderr": proc.stderr[-2048:],
    }


def _import_line(name: str) -> str:
    return f"@instructions/{name}.md"


def _add_import(repo_root: Path, name: str) -> dict:
    """Give a new base instruction file its own section and import line in AGENTS.md."""
    agents = repo_root / AGENTS_REL
    line = _import_line(name)
    if not agents.is_file():
        return {"ok": False, "added": False, "error": f"{AGENTS_REL} not found; add {line} there by hand"}
    text = agents.read_text()
    if any(existing.strip() == line for existing in text.splitlines()):
        return {"ok": True, "added": False, "line": line}
    heading = name.replace("-", " ").replace("_", " ").capitalize()
    block = f"## {heading}\n\n{line}\n\n"
    # Instructions go above the memory index, which closes the imported part.
    marker = "## Long-term memory"
    if marker in text:
        text = text.replace(marker, block + marker, 1)
    else:
        text = text.rstrip("\n") + "\n\n" + block.rstrip("\n") + "\n"
    try:
        agents.write_text(text)
    except OSError as exc:
        return {"ok": False, "added": False, "error": str(exc)}
    return {"ok": True, "added": True, "path": AGENTS_REL, "line": line}


def _drop_import(repo_root: Path, name: str) -> dict:
    """Remove a deleted instruction file's import line, and its heading when nothing else is under it."""
    agents = repo_root / AGENTS_REL
    line = _import_line(name)
    if not agents.is_file():
        return {"ok": True, "removed": False}
    lines = agents.read_text().splitlines()
    at = next((i for i, existing in enumerate(lines) if existing.strip() == line), None)
    if at is None:
        return {"ok": True, "removed": False}
    drop = {at}
    # The section scaffold made: its heading goes too when the import was all it held.
    above = next((i for i in range(at - 1, -1, -1) if lines[i].strip()), None)
    below = next((i for i in range(at + 1, len(lines)) if lines[i].strip()), None)
    if above is not None and lines[above].startswith("## ") and (below is None or lines[below].startswith("#")):
        drop.add(above)
    text = "\n".join(existing for i, existing in enumerate(lines) if i not in drop)
    while "\n\n\n" in text:
        text = text.replace("\n\n\n", "\n\n")
    try:
        agents.write_text(text.rstrip("\n") + "\n")
    except OSError as exc:
        return {"ok": False, "removed": False, "error": str(exc)}
    return {"ok": True, "removed": True, "path": AGENTS_REL, "line": line}


def _render_artifacts(repo_root: Path) -> dict:
    """Re-render, so the tools that read the flattened instructions get the change."""
    from .render import render  # local import: render imports little, but keep the tool modules independent

    result = render(scope="artifacts", repo_path=str(repo_root))
    return {"ok": result.get("ok", False)}

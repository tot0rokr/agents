#!/usr/bin/env bash
# Convert shared/commands/*.md (Markdown with YAML frontmatter) to
# gemini/commands/*.toml (Gemini CLI's required format).
#
# Frontmatter fields: description, model (ignored — Gemini commands carry
# no model field). Markdown body becomes the `prompt` field.
#
# Subdirectories under shared/commands/ map to namespace separators:
# shared/commands/git/commit.md -> gemini/commands/git/commit.toml
# (Gemini renders these as `/git:commit`.)
#
# Only the base's own commands: gemini/commands/ is tracked in this public
# repo, so a command an overlay supplies (recorded in
# overlays/applied.local.json, or a symlink into overlays/) is left out.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC_DIR="$REPO_ROOT/shared/commands"
DST_DIR="$REPO_ROOT/gemini/commands"

command -v python3 >/dev/null || { echo "python3 is required" >&2; exit 1; }

# Clear stale generated files (keep .gitkeep).
find "$DST_DIR" -name '*.toml' -type f -delete

python3 - "$SRC_DIR" "$DST_DIR" "$REPO_ROOT" <<'PY'
import os, pathlib, re, sys, json

src = pathlib.Path(sys.argv[1])
dst = pathlib.Path(sys.argv[2])
repo = pathlib.Path(sys.argv[3])

try:
    applied = json.loads((repo / "overlays" / "applied.local.json").read_text())
    owned = {item["link"] for item in applied.get("links", []) if isinstance(item, dict) and "link" in item}
except (OSError, ValueError, AttributeError):
    owned = set()

def overlay_owned(md):
    rel = md.relative_to(repo).as_posix()
    if rel in owned or any(rel.startswith(link.rstrip("/") + "/") for link in owned):
        return True
    return md.is_symlink() and "overlays" in pathlib.PurePath(os.readlink(md)).parts

frontmatter_re = re.compile(r"^---\s*\n(.*?)\n---\s*\n(.*)$", re.DOTALL)

def parse_frontmatter(text):
    m = frontmatter_re.match(text)
    if not m:
        return {}, text
    fm_text, body = m.group(1), m.group(2)
    fm = {}
    for line in fm_text.splitlines():
        if ":" not in line:
            continue
        k, _, v = line.partition(":")
        fm[k.strip()] = v.strip().strip('"').strip("'")
    return fm, body

def toml_escape(s):
    # use triple-quoted basic string for multi-line prompts
    return '"""\n' + s.replace('"""', '\\"""') + '\n"""'

for md in sorted(src.rglob("*.md")):
    if overlay_owned(md):
        print(f"skip {md.relative_to(repo)} (an overlay's)")
        continue
    rel = md.relative_to(src)
    out = dst / rel.with_suffix(".toml")
    out.parent.mkdir(parents=True, exist_ok=True)
    fm, body = parse_frontmatter(md.read_text())
    desc = fm.get("description", "")
    lines = []
    if desc:
        lines.append(f'description = {json.dumps(desc)}')
    lines.append(f"prompt = {toml_escape(body.strip())}")
    out.write_text("\n".join(lines) + "\n")
    print(f"wrote {out}")
PY

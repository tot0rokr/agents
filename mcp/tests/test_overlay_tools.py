"""overlay_* — the structured front for the repo's own overlay script."""

from __future__ import annotations

import json
import os
import subprocess
from unittest import mock

from tests._helpers import (
    HarnessTestCase,
    _git,
    make_checkout_overlay,
    make_overlay,
    overlay_cli,
    register_and_install,
)


def _commit_all(root, message: str) -> None:
    _git(root, "add", "-A")
    _git(root, "-c", "user.name=t", "-c", "user.email=t@e", "commit", "-qm", message)


class OverlayToolTests(HarnessTestCase):
    def setUp(self) -> None:
        super().setUp()
        from integrated_harness_kit_mcp.tools import overlay

        self.overlay = overlay
        make_overlay(
            self.repo,
            "work",
            priority=60,
            memories={"internal": "---\nname: internal\n---\n\nx\n"},
            manifest_extra={
                "claims": {"paths": [str(self.tmp_path / "workdir")], "remotes": ["*.internal"]}
            },
        )
        make_overlay(
            self.repo,
            "personal",
            priority=50,
            memories={"mine": "---\nname: mine\n---\n\nx\n"},
            manifest_extra={"claims": {"default": True}},
        )
        register_and_install(self.repo, "work", priority=60)
        register_and_install(self.repo, "personal", priority=50)

    def test_list_reports_priority_links_and_cleanliness(self):
        result = self.overlay.overlay_list(repo_path=str(self.repo))
        self.assertTrue(result["ok"], result)
        by_alias = {entry["alias"]: entry for entry in result["overlays"]}
        self.assertEqual(by_alias["work"]["priority"], 60)
        self.assertEqual(by_alias["work"]["links"], 1)
        self.assertTrue(by_alias["work"]["cloned"])
        self.assertFalse(by_alias["work"]["dirty"])

    def test_list_sees_a_dirty_overlay(self):
        (self.repo / "overlays" / "work" / "memory" / "scratch.md").write_text("x\n")
        by_alias = {
            entry["alias"]: entry
            for entry in self.overlay.overlay_list(repo_path=str(self.repo))["overlays"]
        }
        self.assertTrue(by_alias["work"]["dirty"])

    def test_route_picks_the_claiming_overlay(self):
        workdir = self.tmp_path / "workdir"
        workdir.mkdir()
        result = self.overlay.overlay_route(str(workdir), repo_path=str(self.repo))
        self.assertTrue(result["ok"], result)
        self.assertEqual(result["alias"], "work")
        self.assertIn("workdir", result["explain"])

    def test_route_falls_back_to_the_default_overlay(self):
        other = self.tmp_path / "elsewhere"
        other.mkdir()
        result = self.overlay.overlay_route(str(other), repo_path=str(self.repo))
        self.assertEqual(result["alias"], "personal")

    def test_install_relinks_after_a_change(self):
        (self.repo / "overlays" / "work" / "memory" / "added.md").write_text("---\nname: added\n---\n")
        result = self.overlay.overlay_install("work", repo_path=str(self.repo))
        self.assertTrue(result["ok"], result)
        self.assertTrue((self.repo / "shared" / "memory" / "added.md").is_symlink())

    def test_install_dry_run_reports_and_changes_nothing(self):
        (self.repo / "overlays" / "work" / "memory" / "added.md").write_text("---\nname: added\n---\n")
        result = self.overlay.overlay_install("work", repo_path=str(self.repo), dry_run=True)
        self.assertTrue(result["ok"], result)
        self.assertIn("LINK  shared/memory/added.md", result["stdout"])
        self.assertIn("dry run: nothing was changed", result["stdout"])
        self.assertFalse((self.repo / "shared" / "memory" / "added.md").exists())

    def test_remove_unlinks_and_forgets(self):
        result = self.overlay.overlay_remove("work", repo_path=str(self.repo))
        self.assertTrue(result["ok"], result)
        self.assertFalse((self.repo / "shared" / "memory" / "internal.md").exists())
        aliases = [e["alias"] for e in self.overlay.overlay_list(repo_path=str(self.repo))["overlays"]]
        self.assertEqual(aliases, ["personal"])

    def test_commit_inside_the_overlay(self):
        (self.repo / "overlays" / "work" / "memory" / "new.md").write_text("---\nname: new\n---\n")
        result = self.overlay.overlay_commit(
            "work", "add a memory", repo_path=str(self.repo)
        )
        self.assertTrue(result["ok"], result)
        self.assertIn("memory/new.md", result["files"])
        self.assertIn("add a memory", result["head"])

    def test_commit_refuses_an_empty_message_and_a_clean_tree(self):
        self.assertFalse(self.overlay.overlay_commit("work", "   ", repo_path=str(self.repo))["ok"])
        clean = self.overlay.overlay_commit("work", "nothing to do", repo_path=str(self.repo))
        self.assertFalse(clean["ok"])
        self.assertIn("nothing staged", clean["error"])

    def test_commit_in_a_checkout_overlay_takes_only_its_tracked_changes(self):
        # A checkout-mode clone's worktree is the harness root, so `git add -A`
        # there would take in the base repo's files too.
        clone = self.repo / "overlays" / "co"
        clone.mkdir(parents=True)
        _git(clone, "init", "-q", "-b", "main")
        _git(clone, "config", "core.worktree", "../../..")
        _git(clone, "config", "status.showUntrackedFiles", "no")
        (clone / "overlay.json").write_text(json.dumps({"name": "co", "priority": 70}))
        (self.repo / "shared" / "memory" / "co.md").write_text("one\n")
        _git(clone, "add", "-f", "overlay.json", "../../shared/memory/co.md")
        _git(clone, "-c", "user.name=t", "-c", "user.email=t@e", "commit", "-qm", "co")
        (self.repo / "shared" / "memory" / "co.md").write_text("two\n")
        (self.repo / "stray.md").write_text("not the overlay's\n")

        result = self.overlay.overlay_commit("co", "edit", repo_path=str(self.repo))
        self.assertTrue(result["ok"], result)
        self.assertEqual(result["files"], ["shared/memory/co.md"])
        refused = self.overlay.overlay_commit("co", "x", paths=["../../stray.md"], repo_path=str(self.repo))
        self.assertFalse(refused["ok"])
        self.assertIn("escapes", refused["error"])

        # Its own files sit under overlays/, which the shared .gitignore ignores.
        (self.repo / ".gitignore").write_text("overlays/\n")
        (clone / "overlay.json").write_text(json.dumps({"name": "co", "priority": 71}))
        (clone / "notes.md").write_text("new\n")
        named = self.overlay.overlay_commit("co", "own files", paths=["overlay.json", "notes.md"], repo_path=str(self.repo))
        self.assertTrue(named["ok"], named)
        self.assertEqual(sorted(named["files"]), ["overlays/co/notes.md", "overlays/co/overlay.json"])

    def test_commit_refuses_a_path_outside_the_overlay(self):
        result = self.overlay.overlay_commit(
            "work", "sneaky", paths=["../../shared/memory"], repo_path=str(self.repo)
        )
        self.assertFalse(result["ok"])
        self.assertIn("escapes", result["error"])

    def test_commit_refuses_a_local_file_an_old_gitignore_lets_through(self):
        work = self.repo / "overlays" / "work"
        # The template's .gitignore before *.local.toml joined it.
        (work / ".gitignore").write_text("*.local.json\n")
        _commit_all(work, "ignore *.local.json")
        (work / "settings").mkdir()
        (work / "settings" / "codex.local.toml").write_text('[mcp_servers.rig.env]\nTOKEN = "x"\n')
        (work / "memory" / "new.md").write_text("---\nname: new\n---\n")
        head = _git(work, "rev-parse", "HEAD").stdout

        refused = self.overlay.overlay_commit("work", "add a memory", repo_path=str(self.repo))
        self.assertFalse(refused["ok"], refused)
        self.assertEqual(refused["refused"], ["settings/codex.local.toml"])
        self.assertIn("'*.local.toml'", refused["error"])
        self.assertEqual(_git(work, "rev-parse", "HEAD").stdout, head)
        self.assertNotIn("codex.local.toml", _git(work, "diff", "--cached", "--name-only").stdout)

        (work / ".gitignore").write_text("*.local.json\n*.local.toml\n")
        result = self.overlay.overlay_commit("work", "add a memory", repo_path=str(self.repo))
        self.assertTrue(result["ok"], result)
        self.assertEqual(sorted(result["files"]), [".gitignore", "memory/new.md"])

    def test_commit_refuses_a_named_local_file_without_any_gitignore(self):
        work = self.repo / "overlays" / "work"
        (work / "vars.local.json").write_text('{"HOST": "this-machine"}\n')
        result = self.overlay.overlay_commit(
            "work", "vars", paths=["vars.local.json"], repo_path=str(self.repo)
        )
        self.assertFalse(result["ok"], result)
        self.assertEqual(result["refused"], ["vars.local.json"])
        self.assertEqual(_git(work, "diff", "--cached", "--name-only").stdout, "")

    def test_commit_refuses_a_nested_local_file_whatever_the_pathspec_mode(self):
        # Under GIT_GLOB_PATHSPECS a "*.local.toml" pathspec no longer matches
        # across "/", and under GIT_LITERAL_PATHSPECS it matches nothing.
        work = self.repo / "overlays" / "work"
        (work / ".gitignore").write_text("*.local.json\n")
        (work / "settings").mkdir()
        (work / "settings" / "codex.local.toml").write_text('[mcp_servers.rig.env]\nTOKEN = "x"\n')
        for var in ("GIT_GLOB_PATHSPECS", "GIT_LITERAL_PATHSPECS"):
            with self.subTest(var), mock.patch.dict(os.environ, {var: "1"}):
                result = self.overlay.overlay_commit("work", "sweep", repo_path=str(self.repo))
                self.assertFalse(result["ok"], result)
                self.assertEqual(result["refused"], ["settings/codex.local.toml"])
                self.assertNotEqual(_git(work, "cat-file", "-e", "HEAD:settings/codex.local.toml").returncode, 0)

    def test_commit_refuses_editing_a_tracked_local_file_but_lets_it_be_untracked(self):
        work = self.repo / "overlays" / "work"
        (work / "vars.local.json").write_text('{"HOST": "old"}\n')
        _commit_all(work, "swept in before it was ignored")
        (work / ".gitignore").write_text("*.local.json\n*.local.toml\n")
        _commit_all(work, "ignore machine-local files")
        # Tracked, so the new ignore rule no longer applies to it.
        (work / "vars.local.json").write_text('{"HOST": "new"}\n')
        refused = self.overlay.overlay_commit("work", "edit", repo_path=str(self.repo))
        self.assertFalse(refused["ok"], refused)
        self.assertEqual(refused["refused"], ["vars.local.json"])

        _git(work, "rm", "-q", "--cached", "vars.local.json")
        result = self.overlay.overlay_commit("work", "stop tracking vars.local.json", repo_path=str(self.repo))
        self.assertTrue(result["ok"], result)
        self.assertEqual(result["files"], ["vars.local.json"])
        self.assertNotEqual(_git(work, "cat-file", "-e", "HEAD:vars.local.json").returncode, 0)
        self.assertTrue((work / "vars.local.json").is_file())

    def test_commit_on_an_unknown_overlay(self):
        self.assertFalse(self.overlay.overlay_commit("ghost", "m", repo_path=str(self.repo))["ok"])

    def test_setup_defaults_to_a_dry_run(self):
        manifest = self.repo / "overlays" / "work" / "overlay.json"
        data = json.loads(manifest.read_text())
        marker = self.tmp_path / "setup-marker"
        data["setup"] = [
            {
                "id": "make-marker",
                "description": "creates a marker",
                "check": f"test -f {marker}",
                "run": f"touch {marker}",
            }
        ]
        manifest.write_text(json.dumps(data, indent=2))

        dry = self.overlay.overlay_setup("work", repo_path=str(self.repo))
        self.assertFalse(dry["executed"])
        self.assertIn("dry run", dry["stdout"])
        self.assertFalse(marker.exists())

        wet = self.overlay.overlay_setup("work", yes=True, repo_path=str(self.repo))
        self.assertTrue(wet["executed"])
        self.assertTrue(marker.exists())

    def test_add_registers_an_in_place_clone(self):
        make_overlay(self.repo, "third", priority=70)
        result = self.overlay.overlay_add("third", priority=70, repo_path=str(self.repo))
        self.assertTrue(result["ok"], result)
        aliases = [e["alias"] for e in self.overlay.overlay_list(repo_path=str(self.repo))["overlays"]]
        self.assertIn("third", aliases)

    def test_tools_degrade_when_the_repo_has_no_overlay_script(self):
        (self.repo / "scripts" / "overlay.py").unlink()
        result = self.overlay.overlay_list(repo_path=str(self.repo))
        self.assertFalse(result["ok"])
        self.assertIn("overlay.py", result["error"])


class OverlayCliSanityTests(HarnessTestCase):
    """The fixture itself must be exercising the real script."""

    def test_status_is_clean_after_install(self):
        make_overlay(self.repo, "work", priority=60)
        register_and_install(self.repo, "work", priority=60)
        proc: subprocess.CompletedProcess = overlay_cli(self.repo, "status")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("clean", proc.stdout)


class OverlayFileTests(HarnessTestCase):
    """overlay_file: the MCP side of AGENTS.md's 'file it with overlay.py file'."""

    def setUp(self) -> None:
        super().setUp()
        from integrated_harness_kit_mcp.tools import overlay

        self.overlay = overlay
        self.root = make_checkout_overlay(self.repo, "co", priority=70)
        register_and_install(self.repo, "co", priority=70)

    def loose(self, name: str) -> str:
        rel = f"shared/memory/{name}.md"
        (self.repo / rel).write_text(f"---\nname: {name}\n---\n\nbody\n")
        return rel

    def test_an_unfiled_memory_goes_to_a_checkout_overlay_in_place(self):
        rel = self.loose("for_co")
        result = self.overlay.overlay_file(rel, "co", repo_path=str(self.repo))
        self.assertTrue(result["ok"], result)
        tracked = _git(self.root, "ls-files", "--full-name", "--", f"../../{rel}").stdout.split()
        self.assertEqual(tracked, [rel])
        self.assertTrue((self.repo / rel).is_file())

    def test_an_unfiled_memory_goes_to_the_base(self):
        rel = self.loose("for_base")
        result = self.overlay.overlay_file(rel, "base", repo_path=str(self.repo))
        self.assertTrue(result["ok"], result)
        staged = _git(self.repo, "diff", "--cached", "--name-only").stdout.split()
        self.assertIn(rel, staged)

    def test_a_host_line_never_goes_to_the_base(self):
        rel = self.loose("host_only")
        result = self.overlay.overlay_file(rel, "base", host="box1", repo_path=str(self.repo))
        self.assertFalse(result["ok"], result)

    def test_paths_outside_the_repo_and_filed_files_are_refused(self):
        self.assertFalse(self.overlay.overlay_file("../outside.md", "co", repo_path=str(self.repo))["ok"])
        rel = self.loose("twice")
        self.assertTrue(self.overlay.overlay_file(rel, "co", repo_path=str(self.repo))["ok"])
        self.assertFalse(self.overlay.overlay_file(rel, "co", repo_path=str(self.repo))["ok"])

# review-vim-diff reference

## Commands

`review.sh` lives next to this file. Run `review.sh help` for the usage text.

| Command | What it does |
| --- | --- |
| `prepare NAME [--repo DIR] [--purpose P] LABEL=REF...` | One worktree per unit at `../<repo>-<P>-<LABEL>` on branch `<P>/<LABEL>`, checked out at `REF`. `P` defaults to `review`. Recorded as `created: true`. |
| `add NAME LABEL=DIR[@BASE[..TARGET]]...` | Register a worktree made some other way. Recorded as `created: false`; teardown never removes it. With `..TARGET`, both sides are refs and the right pane is read-only. |
| `open NAME [--index FILE] [--check-only]` | Builds the tab table, runs the headless check, then opens one editor in a new tmux window by typing the user's own command into that window's shell. Prints the full tab index. `--check-only` stops after the check and prints the index it would open. |
| `index NAME` | Prints the full tab index of the last open. |
| `status [NAME]` | Lists reviews, or one review's units, their changed-file counts and its window. |
| `export-diffs NAME OUTDIR [LABEL:PATH...]` | Writes `OUTDIR/<LABEL>.diff` for the picked files, or every file when none is given. New, untracked files are diffed against `/dev/null`. |
| `close NAME` | Sends `:qa` to the editor, then closes the window. Exit 3 when the editor refuses (unsaved buffers), exit 4 when the window runs another program. |
| `teardown NAME [--yes]` | Without `--yes`, prints the plan. With `--yes`, closes the review, backs up each removable unit, then removes its worktree and branch. |

teardown removes a unit only when `prepare` made it and its branch tip is still the commit `prepare` started from. A unit with commits of its own is skipped, and so is one whose untracked and ignored files exceed the backup limit.

## State

Each review keeps its files in `$REVIEW_VIM_DIFF_HOME/<name>/`, by default `~/.local/state/review-vim-diff/<name>/`.

| File | Contents |
| --- | --- |
| `manifest.json` | The review: name, optional title and index file, units, the open tmux window. |
| `tabs.tsv` | The tab table of the last open. `tabs.prev.tsv` is the one before it; `tabs.new.tsv` is a check-only result. |
| `session.vim`, `check-session.vim` | Generated; they point the editor at the manifest and a tab table and source `review.vim`. |
| `INDEX.md` | The findings index the agent writes; shown on tab 1. Any path works through `open --index`. |
| `backup-<time>/` | Written by teardown: `<label>.patch` (`git diff --binary HEAD`), `<label>-untracked.tar` (untracked and ignored files), `branches.tsv` (label, branch, tip). |

### manifest.json

```json
{
  "name": "demo",
  "title": null,
  "index": "/abs/path/INDEX.md",
  "units": [
    {
      "label": "c1", "dir": "/abs/repo-review-c1", "repo": "/abs/repo",
      "branch": "review/c1", "base": "HEAD", "target": null,
      "start_sha": "…", "created": true
    }
  ],
  "tmux": { "session": "main", "window_id": "@12", "pane_id": "%40" }
}
```

A unit teardown has removed gets `"removed": true` and drops out of every later command. `title`, when set, heads the file list.

### tabs.tsv

Tab-separated, one row per changed file, in unit order, header line starting with `#`:

```
tab  label  status  binary  path  old_path  prev
```

- `tab` is the editor tab, or `-` for a binary file, which is listed but gets no tab. Tab 1 is always the index.
- `status` is `M`, `A` (new or untracked), `D` or `R` (renames are detected only between two refs).
- `prev` is the file's tab in the previous open, empty when it is new.
- Files a unit already showed keep their order; files new to the unit go to its end, so reopening moves as few tabs as possible.

### Restoring a backup

```
git -C <fresh worktree at start_sha> apply --binary backup-<time>/<label>.patch
tar -xf backup-<time>/<label>-untracked.tar -C <fresh worktree>
```

## Environment

| Variable | Default | Meaning |
| --- | --- | --- |
| `REVIEW_VIM_DIFF_HOME` | `$XDG_STATE_HOME/review-vim-diff` | Where reviews keep their state. |
| `REVIEW_VIM_DIFF_CMD` | `vim` | What `open` types into the user's shell. The shell resolves aliases and functions. |
| `REVIEW_VIM_DIFF_BIN` | from the shell | Editor binary for the headless check (`vim` or `nvim`). By default, what `CMD` resolves to in a login interactive shell. |
| `REVIEW_VIM_DIFF_MAX_BACKUP_MB` | `500` | teardown skips a unit whose untracked and ignored files exceed this. |
| `REVIEW_VIM_DIFF_TIMEOUT` | `180` | Seconds the headless check may take. |

In the editor, `g:review_sidebar_width` (default 36) sets the file list's width.

## Editor layout and keys

- Tab 1: the file list on the left, the index file on the right.
- Every other tab: the file list, the original at the unit's base (read-only), the fix. Original and fix are in diff mode with line numbers.
- File list lines: `<tab> <flag> <name>`. The flag is blank for a modification, `A`, `D`, `R`, or `B` for a binary file without a tab. Names shared inside a unit get their parent directory; long names are shortened in the middle with `~`.
- Keys, all buffer-local: `<CR>` or a double click on a list line opens that tab with the cursor on the fix; `<Leader>i` (or `:ReviewIndex`) returns to tab 1 on the line of the tab just left; `<Leader>t` (or `:ReviewSidebarToggle`) hides or shows the list in every file tab. The editor's own keys work as usual: `gt`/`gT`, `{N}gt`, `]c`/`[c`, `zR`, `:ls`, `:b N`.
- No global option is changed. The tab line is filled only when the user's config leaves it empty.

## fixes.json for export.html

`export.html` fetches `fixes.json` and `<label>.diff` from its own directory.

```json
{
  "title": "Fixes to apply",
  "subtitle": "optional line under the title",
  "intro": ["bullet", "bullet with `code`"],
  "labels": { "problem": "Problem", "fix": "Fix", "tab": "tab", "added": "added",
              "original": "original", "fixed": "fixed", "new_file": "new file",
              "none": "none", "no_diff": "No diff for this file." },
  "grades": { "must": "Must", "should": "Should", "judge": "Judge" },
  "units": [
    {
      "label": "c1", "subject": "commit subject", "worktree": "../repo-review-c1",
      "note": "optional text",
      "items": [
        { "file": "path/in/repo.c", "tab": "3", "grade": "must", "hunks": [1],
          "title": "optional", "problem": "text", "fix": "text\n- a list item" }
      ]
    }
  ]
}
```

- `labels` and `grades` override the English defaults; write them in the user's language.
- `tab` is the review tab number, or null for a file the review did not show (rendered as "added").
- `hunks` picks hunks by their 1-based position in that file's diff; leave it out to show all.
- Text fields are plain text: backticks become code, lines starting with `- ` become a list, other lines become paragraphs.
- Line ranges come from the hunk headers: `original L2–8 → fixed L2–9`.

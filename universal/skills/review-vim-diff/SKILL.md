---
name: review-vim-diff
description: Review proposed, uncommitted fixes held in git worktrees in one tmux window running the user's own vim or nvim, with a file list beside every tab and the original left of the fix in diff mode. Also prints the full tab index, exports picked fixes as a highlighted per-commit diff artifact, and closes or tears the review down. Invoked only by the user typing /review-vim-diff; after that, follow the user's plain-language requests for the rest of the review.
disable-model-invocation: true
---

# Review fixes in vim, side by side

The user starts this skill with `/review-vim-diff`, optionally followed by what they want. From then on, do what they ask in plain words; the table below maps requests to steps. Every step uses `review.sh` next to this file:

```bash
RV=~/.claude/skills/review-vim-diff/review.sh
```

[reference.md](reference.md) has the commands, the state files, the editor keys and the `fixes.json` format.

## What the user may ask, and what to do

| The user says (examples) | Step |
| --- | --- |
| "커밋별로 worktree 만들어", "make a worktree per commit" | 1. Prepare |
| "이거 고쳐서 넣어", "apply these fixes" | 2. Put the fixes in |
| "띄워줘", "다시 띄워", "open it", "reopen with bnic.c" | 4. Open |
| "목차 보여줘", "탭 번호 다시", "show the index" | 5. `review.sh index NAME`, then the full table |
| "36번 뭐야?", "40 설명좀", "what is tab 36" | 5. Explain a tab |
| "3, 12 라이선스만, 28 … 아티팩트로 정리" | 6. Export |
| "창 닫아", "리뷰 닫아", "close it" | 7. Close |
| "정리해", "worktree 지우고 되돌려", "tear it down" | 7. Teardown, after approval |

When a request could mean close or teardown ("닫아줘"), close, and say in one line that the worktrees stay until they ask for teardown.

## When not to use it

- The user only wants to see a diff: answer with text.
- One or two files: show the diff inline.
- Code or pull-request review, or applying fixes to history (commit, rebase, push): those are other work. This skill shows fixes; it never commits or pushes.

## 1. Prepare the units

A unit is what one worktree holds: one commit when the fixes rewrite history, one topic otherwise.

```bash
$RV prepare NAME --repo <repo> [--purpose fix] LABEL=REF ...   # creates and records worktrees
$RV add NAME LABEL=DIR[@BASE[..TARGET]] ...                    # registers an existing one
```

- `prepare` makes `../<repo>-<purpose>-<label>` on branch `<purpose>/<label>` at `REF`, so the worktree's `HEAD` is the original and its working tree holds the fixes.
- Only units `prepare` made can be torn down. Worktrees added with `add` stay.
- Pick `NAME` once per review (letters, digits, `.`, `_`, `-`) and reuse it.

## 2. Put the fixes in

- Change files only with the Edit or Write tool. Never commit in a unit's worktree.
- Units are independent; so are files inside one unit. Split work across subagents by disjoint files. Each brief carries: the worktree path, the files it owns, the exact locations with the proposed wording, "Edit/Write only, no sed or scripts", and "no git command that changes state".
- Check the result: `git -C <worktree> diff --stat`. When only comments should change, compare the code with comments stripped (for C, `gcc -fpreprocessed -dD -E` on both versions). When a fix claims where code came from, compare it with the upstream source line by line before writing the claim.

## 3. Write the index

Write `INDEX.md` in the review's state directory (`~/.local/state/review-vim-diff/NAME/` unless `REVIEW_VIM_DIFF_HOME` is set), in the user's language: per unit, each file with its problem, the fix, and anything the user must decide or check. Tab 1 shows it.

## 4. Open

```bash
$RV open NAME --index <path to INDEX.md>
```

- It runs a headless check first (the editor with no user config, isolated from the user's tmux), then opens a new tmux window and types the user's own `vim` command into that window's shell, so their alias (for example `vim` to `nvim`), config, plugins and keys apply.
- Outside tmux it prints the command for the user to run instead.
- Relay the window it names and **the whole index table it prints, every row, every time**, including after a reopen. Rows changed since the last open carry `new` or `was N`; files that left are listed under the table. Never report only the changed rows.
- Tell the user the keys once: `<CR>` on a list line opens that tab, `<Leader>i` goes back to the index, `<Leader>t` hides or shows the list, `]c`/`[c` jump between changes.
- Reopening (after adding or removing fixes) closes the old window first. If `close` refuses because the editor has unsaved buffers, tell the user to save or discard them; do not force it.

## 5. During the review

- A tab number from the user: look it up with `$RV index NAME` (or the review's `tabs.tsv`), then answer from the actual diff: `git -C <worktree> diff HEAD -- <path>`.
- Answer what the fix changes, why, and what still needs a decision. Cite `path:line` in the unit's commit.
- When the user changes the set of fixes, reopen and relay the whole new index.

## 6. Export picked fixes as an artifact

1. Map the user's picks (tab numbers, ranges, files, "license only" meaning one hunk) to `LABEL:PATH` pairs.
2. Write the diffs into a directory under the scratchpad (the Artifact tool only publishes from the working directory or the scratchpad):
   ```bash
   $RV export-diffs NAME <scratchpad>/<name>-export LABEL:PATH ...
   ```
3. Copy `export.html` there with `cp`, then use Edit to give its `<title>` a specific name.
4. Write `fixes.json` with the Write tool (format in reference.md): one unit per worktree, one item per file, with the tab, grade, `hunks` when only some hunks are picked, problem and fix in the user's language, and `labels`/`grades` in that language too.
5. Check it renders: `node ~/.claude/skills/review-vim-diff/test/render_smoke.js <export.html> <dir>` prints each item's line ranges and exits 1 on an item with no diff.
6. Publish the page with every `.diff` in `files`, each with `contentType: "text/plain"`, plus `fixes.json`. To add the section to an existing artifact instead, port the renderer from `export.html` into that page and republish it at the same path.
7. If the artifact is shared, say so: viewers see the update immediately.

## 7. Close and tear down

```bash
$RV close NAME              # quit the editor, close its window; worktrees stay
$RV teardown NAME           # prints the plan, changes nothing
$RV teardown NAME --yes     # only after the user approves this plan, this time
```

- teardown backs up each removable unit (`<label>.patch`, untracked and ignored files as a tar, branch tips) into the review's `backup-<time>/`, then removes the worktree and its branch.
- It removes only units `prepare` made whose branch still points at the starting commit. It skips units with commits of their own and units whose untracked files exceed the backup limit, and never touches worktrees registered with `add`.
- Show the plan and get approval every time before `--yes`, even if teardown was approved earlier in the session. Removing worktrees and deleting branches is hard to reverse.
- Never close or tear down on your own, for example because a task ended. If a review is still open at the end of a session, mention it.
- The review's state directory (index, manifest, backups) stays after teardown; delete it only when the user asks.

## Red flags

- Opening the editor with `tmux new-window "vim …"` or `send-keys` of a full path to a binary: that skips the user's shell, so aliases and config do not apply. Use `review.sh open`.
- Changing global vim options, or writing to the user's vimrc or init files.
- Reporting only the rows that moved after a reopen.
- Running `teardown --yes`, `git worktree remove` or `git branch -D` without the user approving that run.
- Acting on a tmux target without checking it still exists: tmux answers `-t` with a missing target without an error. `review.sh` checks the full window and pane lists first; do the same in any manual step.
- Committing inside a unit's worktree; teardown then skips that unit, and the fixes stop being a reviewable diff.

## Verification

- `open` printed `headless check ok` and the window and index; `ps` shows the user's editor in that window.
- Every tab number you quote matches the latest index the user saw.
- Before an export is published, `render_smoke.js` shows a line range for every item.
- After teardown, `git worktree list` and `git branch` no longer show the removed units, and the backup directory exists.
- Changes to this skill: run `test/run.sh` (docker; builds an image, then runs the end-to-end test with no network) and expect `ALL PASS`.

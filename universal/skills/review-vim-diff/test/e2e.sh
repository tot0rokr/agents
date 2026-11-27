#!/usr/bin/env bash
# End-to-end test of review-vim-diff. Runs inside the container test/run.sh starts.
set -uo pipefail
SKILL=${SKILL:-/skill}
RV="$SKILL/review.sh"
export REVIEW_VIM_DIFF_HOME=$HOME/state
export SHELL=/bin/bash
unset TMUX
fails=0
ok() { echo "PASS $*"; }
bad() { echo "FAIL $*"; fails=$((fails + 1)); }
check() {
	local what=$1
	shift
	if "$@"; then ok "$what"; else bad "$what"; return 1; fi
}
settle() { timeout "$1" tail -f /dev/null || true; }

git config --global user.email test@example.com
git config --global user.name test
git config --global init.defaultBranch main

# A repository with two commits and a side branch that renames a file.
R=$HOME/work/demo
mkdir -p "$R/d1" "$R/d2"
cd "$R" && git init -q
printf 'line1\nline2\nline3\n' >a.c
printf 'keep\n' >gone.txt
printf 'x\n' >old.txt
printf '\000\001\002bin\n' >blob.bin
echo one >d1/same.h
echo two >d2/same.h
git add -A && git commit -qm c1
echo more >>a.c && git commit -qam c2
C1=$(git rev-parse HEAD~1)
C2=$(git rev-parse HEAD)
git checkout -qb side && git mv old.txt new.txt && echo y >>new.txt && git commit -qam side && git checkout -q main
cd "$HOME"

"$RV" prepare demo --repo "$R" u1="$C1" u2="$C2" >prep.txt || { bad prepare; cat prep.txt; }
W1=$HOME/work/demo-review-u1
W2=$HOME/work/demo-review-u2
check "prepare makes one worktree per unit" test -d "$W1" -a -d "$W2"
check "prepare makes the branches" git -C "$R" show-ref --verify -q refs/heads/review/u1

# Proposed fixes: modify, add, delete, binary, two files with the same name.
printf 'line1\nLINE2\nline3\n' >"$W1/a.c"
echo new >"$W1/added.c"
rm "$W1/gone.txt"
printf '\000\011\010bin\n' >"$W1/blob.bin"
echo uno >"$W1/d1/same.h"
echo dos >"$W1/d2/same.h"
echo z >>"$W2/a.c"
git -C "$R" worktree add -q "$HOME/work/demo-side" side
"$RV" add demo side="$HOME/work/demo-side@main..side" >add.txt || { bad add; cat add.txt; }
printf '# index\n\n- notes\n' >"$HOME/INDEX.md"

for ed in vim nvim; do
	if REVIEW_VIM_DIFF_BIN=$ed "$RV" open demo --index "$HOME/INDEX.md" --check-only >"check-$ed.txt" 2>&1; then
		ok "headless check ($ed)"
	else
		bad "headless check ($ed)"
		cat "check-$ed.txt"
	fi
done
check "the index counts 8 tabs" grep -q '^8 tabs' check-vim.txt
check "open prints no shell errors" sh -c "! grep -E 'review\.sh: line [0-9]+:' check-vim.txt check-nvim.txt"

for ed in vim nvim; do
	out=$HOME/checks-$ed.txt
	sess=$REVIEW_VIM_DIFF_HOME/demo/check-session.vim
	if [ "$ed" = nvim ]; then
		timeout 120 nvim --clean --headless -n -S "$sess" -S "$SKILL/test/checks.vim" \
			-c "call RunChecks('$out')" -c 'qa!' >/dev/null 2>&1
	else
		timeout 120 vim -N -u NONE -i NONE -n -es -S "$sess" -S "$SKILL/test/checks.vim" \
			-c "call RunChecks('$out')" -c 'qa!' >/dev/null 2>&1
	fi
	if [ -s "$out" ] && ! grep -q '^FAIL' "$out"; then
		ok "vim behaviour ($ed, $(grep -c '^PASS' "$out") checks)"
	else
		bad "vim behaviour ($ed)"
		cat "$out" 2>/dev/null
	fi
done

# Open through the user's shell inside an isolated tmux server.
echo 'alias vim=nvim' >>"$HOME/.bashrc"
echo '[ -f ~/.bashrc ] && . ~/.bashrc' >>"$HOME/.profile"
tmux -L rvd new-session -d -s t -x 200 -y 50 /bin/bash
export TMUX="$(tmux -L rvd display-message -p '#{socket_path}'),0,0"
"$RV" open demo --index "$HOME/INDEX.md" >open1.txt 2>&1 || { bad "open in tmux"; cat open1.txt; }
M=$REVIEW_VIM_DIFF_HOME/demo/manifest.json
win=$(jq -r '.tmux.window_id // empty' "$M")
pane=$(jq -r '.tmux.pane_id // empty' "$M")
ppid=$(tmux display-message -p -t "$pane" '#{pane_pid}' 2>/dev/null)
check "the user's alias started nvim" sh -c "ps -o args= --ppid '$ppid' | grep -q '^nvim '" ||
	{ ps -o pid,ppid,args -e; cat open1.txt; }
check "open prints the whole index" grep -Eq '^ +2  u1 +M +a\.c' open1.txt

settle 2
tmux send-keys -t "$pane" Escape
tmux send-keys -t "$pane" -l ':tabnext 2 | wincmd b | call setline(1, "dirty")'
tmux send-keys -t "$pane" Enter
settle 1
"$RV" close demo >close1.txt 2>&1
check "close refuses while a buffer is unsaved" test $? -eq 3
tmux send-keys -t "$pane" Escape
tmux send-keys -t "$pane" -l ':tabnext 2 | wincmd b | edit!'
tmux send-keys -t "$pane" Enter
settle 1
"$RV" close demo >close2.txt 2>&1
check "close quits the editor and the window" test $? -eq 0
check "the review window is gone" sh -c "! tmux list-windows -a -F '#{window_id}' | grep -qx '$win'" ||
	{ cat close2.txt; tmux list-windows -a -F '#{window_id} #{window_name} #{pane_current_command}'; }

echo extra >"$W2/zz_new.c"
"$RV" open demo >open2.txt 2>&1 || { bad reopen; cat open2.txt; }
check "reopen marks the new file" grep -Eq 'zz_new\.c +new' open2.txt
check "reopen marks the tab that moved" grep -Eq 'new\.txt +was 8' open2.txt
check "reopen still lists every tab" grep -Eq '^ +2  u1 +M +a\.c' open2.txt

# A review window the user already closed: close must leave every other window alone.
win2=$(jq -r '.tmux.window_id // empty' "$M")
before=$(tmux list-windows -a | wc -l)
tmux kill-window -t "$win2"
"$RV" close demo >close3.txt 2>&1
check "close accepts a window that is already gone" grep -q 'already gone' close3.txt
check "close leaves the other windows alone" test "$(tmux list-windows -a | wc -l)" -eq $((before - 1))

"$RV" export-diffs demo "$HOME/exp" u1:a.c u1:added.c side:new.txt >exp.txt 2>&1 || { bad export; cat exp.txt; }
check "export writes per-unit diffs" test -s "$HOME/exp/u1.diff" -a -s "$HOME/exp/side.diff"
check "export skips units with no picked file" test ! -e "$HOME/exp/u2.diff"
cat >"$HOME/exp/fixes.json" <<'EOF'
{
  "title": "Demo",
  "labels": { "problem": "문제", "fix": "수정" },
  "units": [
    { "label": "u1", "subject": "c1", "items": [
      { "file": "a.c", "tab": "2", "grade": "must", "problem": "x", "fix": "y" },
      { "file": "added.c", "grade": "should", "problem": "p", "fix": "- one\n- two" } ] },
    { "label": "side", "items": [ { "file": "new.txt", "tab": "9", "grade": "judge" } ] }
  ]
}
EOF
if node "$SKILL/test/render_test.js" "$SKILL/export.html" "$HOME/exp" >render.txt 2>&1; then
	ok "export page renders ($(grep -c '^PASS' render.txt) checks)"
else
	bad "export page renders"
	cat render.txt
fi
check "render smoke shows a range for every item" node "$SKILL/test/render_smoke.js" "$SKILL/export.html" "$HOME/exp"
printf '{"units":[{"label":"u1","items":[{"file":"a.c","hunks":[9]}]}]}' >"$HOME/exp-bad.json"
mkdir -p "$HOME/exp-bad" && cp "$HOME/exp/u1.diff" "$HOME/exp-bad/" && cp "$HOME/exp-bad.json" "$HOME/exp-bad/fixes.json"
check "render smoke fails on an item with no diff" sh -c "! node '$SKILL/test/render_smoke.js' '$SKILL/export.html' '$HOME/exp-bad' >/dev/null"

"$RV" teardown demo >plan.txt 2>&1
check "a plan changes nothing" test -d "$W1"
check "the plan keeps the added worktree" grep -Eq 'keep +side' plan.txt
"$RV" prepare demo --repo "$R" u3="$C2" >/dev/null
W3=$HOME/work/demo-review-u3
echo c >>"$W3/a.c" && git -C "$W3" commit -qam mine
"$RV" teardown demo --yes >td.txt 2>&1 || { bad teardown; cat td.txt; }
check "teardown removes the worktree" test ! -d "$W1"
check "teardown removes the branch" sh -c "! git -C '$R' show-ref --verify -q refs/heads/review/u1"
check "teardown keeps the added worktree" test -d "$HOME/work/demo-side"
check "teardown skips a unit with its own commit" test -d "$W3"

bk=$(ls -d "$REVIEW_VIM_DIFF_HOME"/demo/backup-* | head -n 1)
git -C "$R" worktree add -q "$HOME/work/restore" "$C1"
git -C "$HOME/work/restore" apply --binary "$bk/u1.patch"
tar -xf "$bk/u1-untracked.tar" -C "$HOME/work/restore"
check "the backup restores the edit" grep -q LINE2 "$HOME/work/restore/a.c"
check "the backup restores the new file" test -f "$HOME/work/restore/added.c"
check "the backup restores the deletion" test ! -e "$HOME/work/restore/gone.txt"
check "the backup restores the binary" cmp -s "$HOME/work/restore/blob.bin" <(printf '\000\011\010bin\n')

tmux -L rvd kill-server 2>/dev/null || true
echo
if [ "$fails" -eq 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; fi
exit "$fails"

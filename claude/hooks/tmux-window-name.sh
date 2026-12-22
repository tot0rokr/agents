#!/usr/bin/env bash
# Name this Claude pane's tmux window after the Claude session, and keep it in
# step with /rename.
#
# Claude Code puts the session name in the terminal title as "<glyph> <name>"
# (tmux's pane_title) and changes it on /rename. The window name does not
# follow: tmux's automatic name is the foreground command (claude, or node
# under a wrapper), and a window opened with `new-window -n` (fork-session)
# has automatic naming switched off for good. So when a session starts, this
# points the window's automatic-rename-format at the pane title minus its
# leading glyph and switches automatic-rename back on. From then on tmux
# re-reads the title by itself on every status refresh (status-interval), so a
# /rename reaches the window name within seconds without any hook firing.
#
# Actions (the hook event that calls each is in base/settings/claude.json):
#   start — SessionStart (startup, resume): follow the pane title
#   end   — SessionEnd: stop following; the window keeps its last name. Skipped
#           when /clear ends the session (a new one starts in the same pane
#           right away), when the window has other panes, and when the window
#           is not following because of start
# Renaming the window by hand (prefix ,) switches automatic-rename off, so a
# hand-picked name stays until the next session starts in that window.
# No-op outside tmux.
{
set -uo pipefail

command -v tmux >/dev/null 2>&1 || exit 0
[[ -n "${TMUX_PANE:-}" ]] || exit 0
target=$TMUX_PANE
# Strip one leading word made only of non-ASCII characters: Claude's glyph
# (✳ idle, a braille spinner while busy), never part of the name itself.
format='#{s/^[^ -~]+ //:pane_title}'

case "${1:-}" in
  start)
    tmux set-option -w -t "$target" automatic-rename-format "$format" \; \
         set-option -w -t "$target" automatic-rename on 2>/dev/null
    ;;
  end)
    input=""
    # Claude Code writes the hook input and closes stdin; the timeout only
    # guards a manual run whose stdin is a pipe that never closes.
    [[ -t 0 ]] || input=$(timeout 2 cat 2>/dev/null)
    [[ "$input" =~ \"reason\"[[:space:]]*:[[:space:]]*\"clear\" ]] && exit 0
    # Window-local value only (no -g, no -A): empty unless start set it here.
    [[ "$(tmux show-options -wv -t "$target" automatic-rename-format 2>/dev/null)" == "$format" ]] || exit 0
    [[ "$(tmux display-message -p -t "$target" '#{window_panes}' 2>/dev/null)" == 1 ]] || exit 0
    tmux set-option -w -t "$target" automatic-rename off \; \
         set-option -wu -t "$target" automatic-rename-format 2>/dev/null
    ;;
esac
exit 0
}

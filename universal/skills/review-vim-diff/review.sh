#!/usr/bin/env bash
# review-vim-diff: hold proposed fixes in git worktrees, open them in one vim
# inside tmux, print the tab index, export diffs, close, and tear down.
# See reference.md next to this file for the files it keeps.
set -euo pipefail

SKILL_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
STATE_HOME=${REVIEW_VIM_DIFF_HOME:-${XDG_STATE_HOME:-$HOME/.local/state}/review-vim-diff}
MAX_BACKUP_MB=${REVIEW_VIM_DIFF_MAX_BACKUP_MB:-500}
HEADLESS_TIMEOUT=${REVIEW_VIM_DIFF_TIMEOUT:-180}

usage() {
	cat <<'EOF'
usage: review.sh <command> [args]

  prepare NAME [--repo DIR] [--purpose P] LABEL=REF...
        One worktree and branch per unit, at ../<repo>-<P>-<LABEL> on P/<LABEL>.
  add NAME LABEL=DIR[@BASE[..TARGET]]...
        Register an existing worktree. teardown never removes it.
  open NAME [--index FILE] [--check-only]
        Headless check, then open one vim in a new tmux window through the
        user's own shell. Prints the full tab index.
  index NAME        Print the full tab index of the last open.
  status [NAME]     List reviews, or one review's units and window.
  export-diffs NAME OUTDIR [LABEL:PATH...]
        Write OUTDIR/<LABEL>.diff for the picked files (all when none given).
  close NAME        Quit the editor and close its tmux window. Keeps worktrees.
  teardown NAME [--yes]
        Without --yes, print the plan. With --yes, back up each unit's
        uncommitted work, then remove the worktrees and branches prepare made.
EOF
}

die() { printf 'review-vim-diff: %s\n' "$*" >&2; exit 1; }
warn() { printf 'review-vim-diff: %s\n' "$*" >&2; }
need() { command -v "$1" >/dev/null || die "$1 is not installed"; }

check_label() { [[ $1 =~ ^[A-Za-z0-9._-]+$ ]] || die "use letters, digits, . _ - in names and labels: $1"; }
review_dir() { printf '%s/%s' "$STATE_HOME" "$1"; }
manifest_of() { printf '%s/manifest.json' "$(review_dir "$1")"; }

require_review() {
	check_label "$1"
	[ -f "$(manifest_of "$1")" ] || die "no review named $1 (see: review.sh status)"
}

# jq_edit FILE FILTER [jq args...]: rewrite FILE through a jq filter.
jq_edit() {
	local file=$1 filter=$2
	shift 2
	jq "$@" "$filter" "$file" >"$file.tmp"
	mv "$file.tmp" "$file"
}

main_worktree() { git -C "$1" worktree list --porcelain | awk 'NR == 1 { print substr($0, 10) }'; }

new_manifest() {
	local m=$1 name=$2
	mkdir -p "$(dirname "$m")"
	[ -f "$m" ] || jq -n --arg n "$name" '{name: $n, title: null, index: null, units: [], tmux: null}' >"$m"
}

# --- prepare / add ----------------------------------------------------------

cmd_prepare() {
	local name="" repo=$PWD purpose=review specs=()
	while [ $# -gt 0 ]; do
		case $1 in
		--repo) repo=$2; shift 2 ;;
		--purpose) purpose=$2; shift 2 ;;
		*) if [ -z "$name" ]; then name=$1; else specs+=("$1"); fi; shift ;;
		esac
	done
	[ -n "$name" ] && [ ${#specs[@]} -gt 0 ] || die "usage: prepare NAME [--repo DIR] [--purpose P] LABEL=REF..."
	check_label "$name"
	check_label "$purpose"
	local main m spec label ref sha wt br
	main=$(main_worktree "$repo") || die "$repo is not in a git repository"
	m=$(manifest_of "$name")
	new_manifest "$m" "$name"
	for spec in "${specs[@]}"; do
		label=${spec%%=*}
		ref=${spec#*=}
		[ "$label" != "$spec" ] || die "expected LABEL=REF, got $spec"
		check_label "$label"
		jq -e --arg l "$label" '.units[] | select(.label == $l)' "$m" >/dev/null && die "unit $label already exists"
		sha=$(git -C "$main" rev-parse --verify -q "$ref^{commit}") || die "unknown ref: $ref"
		wt="$(dirname "$main")/$(basename "$main")-$purpose-$label"
		br="$purpose/$label"
		[ ! -e "$wt" ] || die "$wt already exists"
		! git -C "$main" show-ref --verify -q "refs/heads/$br" || die "branch $br already exists"
		git -C "$main" worktree add -q -b "$br" "$wt" "$sha"
		jq_edit "$m" '.units += [{label: $l, dir: $d, repo: $r, branch: $b, base: "HEAD",
			target: null, start_sha: $s, created: true}]' \
			--arg l "$label" --arg d "$wt" --arg r "$main" --arg b "$br" --arg s "$sha"
		printf 'prepared %s  %s  (%s at %s)\n' "$label" "$wt" "$br" "${sha:0:12}"
	done
}

cmd_add() {
	local name=${1:-}
	[ -n "$name" ] && [ $# -gt 1 ] || die "usage: add NAME LABEL=DIR[@BASE[..TARGET]]..."
	shift
	check_label "$name"
	local m spec label rest dir base target sha br main
	m=$(manifest_of "$name")
	new_manifest "$m" "$name"
	for spec in "$@"; do
		label=${spec%%=*}
		rest=${spec#*=}
		[ "$label" != "$spec" ] || die "expected LABEL=DIR[@BASE[..TARGET]], got $spec"
		check_label "$label"
		jq -e --arg l "$label" '.units[] | select(.label == $l)' "$m" >/dev/null && die "unit $label already exists"
		dir=${rest%%@*}
		base=HEAD
		target=""
		if [ "$dir" != "$rest" ]; then
			base=${rest#*@}
			if [[ $base == *..* ]]; then
				target=${base#*..}
				base=${base%%..*}
			fi
		fi
		dir=$(cd "$dir" && pwd) || die "no such directory: $dir"
		git -C "$dir" rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "$dir is not a git worktree"
		git -C "$dir" rev-parse --verify -q "$base^{commit}" >/dev/null || die "unknown base ref: $base"
		[ -z "$target" ] || git -C "$dir" rev-parse --verify -q "$target^{commit}" >/dev/null || die "unknown target ref: $target"
		sha=$(git -C "$dir" rev-parse HEAD)
		br=$(git -C "$dir" symbolic-ref -q --short HEAD || true)
		main=$(main_worktree "$dir")
		jq_edit "$m" '.units += [{label: $l, dir: $d, repo: $r, branch: $b, base: $base,
			target: (if $t == "" then null else $t end), start_sha: $s, created: false}]' \
			--arg l "$label" --arg d "$dir" --arg r "$main" --arg b "$br" --arg base "$base" \
			--arg t "$target" --arg s "$sha"
		if [ -n "$target" ]; then
			printf 'added %s  %s  (%s..%s)\n' "$label" "$dir" "$base" "$target"
		else
			printf 'added %s  %s  (%s vs the worktree)\n' "$label" "$dir" "$base"
		fi
	done
}

# --- the tab table -----------------------------------------------------------

# list_unit DIR BASE TARGET: one line per changed file,
#   status<TAB>binary<TAB>path<TAB>old path
list_unit() {
	local dir=$1 base=$2 target=$3 rec st p old b out
	local -A bin=()
	local range=("$base")
	[ -z "$target" ] || range=("$base" "$target")
	while IFS= read -r -d '' rec; do
		[[ $rec == -$'\t'-$'\t'* ]] && bin["${rec#-$'\t'-$'\t'}"]=1
	done < <(git -C "$dir" diff --numstat -z --no-renames "${range[@]}")
	local renames=(--no-renames)
	[ -z "$target" ] || renames=(-M)
	while IFS= read -r -d '' st; do
		old=""
		IFS= read -r -d '' p
		if [[ $st == R* ]]; then
			old=$p
			IFS= read -r -d '' p
			st=R
		fi
		[[ $st == T ]] && st=M
		if [[ $p == *$'\t'* || $p == *$'\n'* ]]; then
			warn "skipping a path with a tab or newline: ${p@Q}"
			continue
		fi
		b=${bin[$p]:-0}
		[[ $b == 1 || -z $old ]] || b=${bin[$old]:-0}
		printf '%s\t%s\t%s\t%s\n' "${st:0:1}" "$b" "$p" "$old"
	done < <(git -C "$dir" diff --name-status -z "${renames[@]}" "${range[@]}")
	[ -z "$target" ] || return 0
	while IFS= read -r -d '' p; do
		if [[ $p == *$'\t'* || $p == *$'\n'* ]]; then
			warn "skipping a path with a tab or newline: ${p@Q}"
			continue
		fi
		out=$(git -C "$dir" diff --no-index --numstat -- /dev/null "$p" 2>/dev/null || true)
		b=0
		[[ $out == -$'\t'-$'\t'* ]] && b=1
		printf 'A\t%s\t%s\t\n' "$b" "$p"
	done < <(git -C "$dir" ls-files -z --others --exclude-standard)
}

# compute_tabs NAME OUT: write the tab table for the current state.
# Files a unit already showed keep their order; new ones go to the unit's end.
compute_tabs() {
	local name=$1 out=$2 m prev rows label dir base target n=2
	m=$(manifest_of "$name")
	prev="$(review_dir "$name")/tabs.tsv"
	{
		printf '# tab\tlabel\tstatus\tbinary\tpath\told\tprev\n'
		while IFS=$'\t' read -r label dir base target; do
			[ -d "$dir" ] || { warn "unit $label: $dir is gone, skipped"; continue; }
			rows=$(list_unit "$dir" "$base" "$target" | sort -t $'\t' -k3,3)
			local -A now=() prevtab=()
			local order=() st bin p old line
			while IFS=$'\t' read -r st bin p old; do
				[ -n "$p" ] || continue
				now[$p]="$st"$'\t'"$bin"$'\t'"$old"
			done <<<"$rows"
			if [ -f "$prev" ]; then
				while IFS=$'\t' read -r line _ _ _ p _; do
					[[ $line == \#* ]] && continue
					prevtab[$p]=$line
					[ -n "${now[$p]+x}" ] && order+=("$p")
				done < <(awk -F '\t' -v l="$label" '$2 == l' "$prev")
			fi
			while IFS=$'\t' read -r st bin p old; do
				[ -n "$p" ] || continue
				[ -n "${prevtab[$p]+x}" ] || order+=("$p")
			done <<<"$rows"
			for p in "${order[@]}"; do
				IFS=$'\t' read -r st bin old <<<"${now[$p]}"
				local tab=-
				if [ "$bin" != 1 ]; then tab=$n; n=$((n + 1)); fi
				printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$tab" "$label" "$st" "$bin" "$p" "$old" "${prevtab[$p]:-}"
			done
			unset now prevtab
		done < <(jq -r '.units[] | select(.removed != true)
			| [.label, .dir, (.base // "HEAD"), (.target // "")] | @tsv' "$m")
	} >"$out"
}

# print_index TABS PREV: the whole table, with a note on every line that
# changed against PREV, then the files that left.
print_index() {
	local tabs=$1 prev=$2
	[ -f "$prev" ] || prev=/dev/null
	awk -F '\t' -v prevfile="$prev" '
	BEGIN {
		while ((getline line < prevfile) > 0) {
			if (line ~ /^#/) continue
			split(line, f, "\t"); had[f[2] "\t" f[5]] = f[1]; anyprev = 1
		}
	}
	/^#/ { next }
	{
		n++; tab[n] = $1; lab[n] = $2; st[n] = $3; path[n] = $5; old[n] = $6
		key = $2 "\t" $5; seen[key] = 1
		note[n] = ""
		if ($4 == 1) note[n] = "binary, no tab"
		else if (anyprev && !(key in had)) note[n] = "new"
		else if (anyprev && had[key] != $1) note[n] = "was " had[key]
		if ($3 == "R") path[n] = $6 " -> " $5
		if (length(lab[n]) > wl) wl = length(lab[n])
		if (length(path[n]) > wp) wp = length(path[n])
	}
	END {
		if (wl < 4) wl = 4
		fmt = "%4s  %-" wl "s  %-2s  %-" wp "s  %s\n"
		printf fmt, "TAB", "UNIT", "ST", "PATH", "NOTE"
		printf fmt, "1", "-", "-", "(index)", ""
		for (i = 1; i <= n; i++) printf fmt, tab[i], lab[i], st[i], path[i], note[i]
		gone = 0
		for (k in had) if (!(k in seen)) {
			if (!gone++) print "\nleft since the last open:"
			split(k, f, "\t"); printf "  %s  %s  (was %s)\n", f[1], f[2], had[k]
		}
		printf "\n%d tabs: 1 index + %d files\n", 1 + n - bins(), n - bins()
	}
	function bins(   c, i) { c = 0; for (i = 1; i <= n; i++) if (tab[i] == "-") c++; return c }
	' "$tabs"
}

# --- editor and tmux ---------------------------------------------------------

# What the user types to start vim. Their shell resolves aliases and functions.
editor_cmd() { printf '%s' "${REVIEW_VIM_DIFF_CMD:-vim}"; }

# The binary behind that command, for the headless check.
editor_bin() {
	if [ -n "${REVIEW_VIM_DIFF_BIN:-}" ]; then
		printf '%s' "$REVIEW_VIM_DIFF_BIN"
		return
	fi
	local word t
	word=$(editor_cmd)
	word=${word%% *}
	# A login interactive shell, like the one a new tmux window starts.
	t=$(timeout 10 "${SHELL:-/bin/bash}" -lic "type $word" </dev/null 2>/dev/null | tail -n 1 || true)
	case $t in
	*nvim*) printf nvim ;;
	*) if command -v vim >/dev/null; then printf vim; else printf nvim; fi ;;
	esac
}

write_session() {
	local file=$1 m=$2 tabs=$3
	{
		printf "let g:review_manifest = '%s'\n" "${m//\'/\'\'}"
		printf "let g:review_tabs = '%s'\n" "${tabs//\'/\'\'}"
		printf "execute 'source ' . fnameescape('%s')\n" "${SKILL_DIR//\'/\'\'}/review.vim"
	} >"$file"
}

headless_check() {
	local session=$1 ed tmpd out rc=0 tabs expected missing errors
	ed=$(editor_bin)
	need "$ed"
	tmpd=$(mktemp -d "${TMPDIR:-/tmp}/rvd.XXXXXX")
	out=$tmpd/check.txt
	if [ "$ed" = nvim ]; then
		env -u TMUX TMUX_TMPDIR="$tmpd" timeout "$HEADLESS_TIMEOUT" nvim --clean --headless -n \
			-S "$session" -c "call ReviewSelfCheck('$out')" -c 'qa!' >/dev/null 2>&1 || rc=$?
	else
		env -u TMUX TMUX_TMPDIR="$tmpd" timeout "$HEADLESS_TIMEOUT" vim -N -u NONE -i NONE -n -es \
			-S "$session" -c "call ReviewSelfCheck('$out')" -c 'qa!' >/dev/null 2>&1 || rc=$?
	fi
	if [ ! -f "$out" ]; then
		rm -rf "$tmpd"
		die "headless check gave no result ($ed exited $rc)"
	fi
	tabs=$(sed -n 's/^tabs=//p' "$out")
	expected=$(sed -n 's/^expected=//p' "$out")
	missing=$(sed -n 's/^sidebar_missing=//p' "$out")
	errors=$(sed -n 's/^errors=//p' "$out")
	if [ "$tabs" != "$expected" ] || [ -n "$missing" ] || [ -n "$errors" ]; then
		cat "$out" >&2
		rm -rf "$tmpd"
		die "headless check failed ($ed)"
	fi
	rm -rf "$tmpd"
	printf 'headless check ok (%s, %s tabs)\n' "$ed" "$tabs"
}

# editor_pid PANE_PID SESSION: the editor started in that pane with that session.
editor_pid() {
	ps -o pid=,args= --ppid "$1" 2>/dev/null | awk -v s="$2" 'index($0, s) { print $1; f = 1 } END { exit !f }'
}

# wait_until TENTHS COMMAND...: retry COMMAND every 0.1 s.
wait_until() {
	local n=$1
	shift
	while [ "$n" -gt 0 ]; do
		"$@" >/dev/null 2>&1 && return 0
		sleep 0.1
		n=$((n - 1))
	done
	return 1
}

pane_has_text() { [ -n "$(tmux capture-pane -p -t "$1" | tr -d '[:space:]')" ]; }
pane_idle() { [ -n "$1" ] && [ -z "$(ps -o pid= --ppid "$1" 2>/dev/null)" ]; }

# tmux answers a -t target that no longer exists without an error, so check
# the full lists before acting on a recorded window or pane.
pane_in_window() {
	tmux list-panes -a -F '#{window_id} #{pane_id}' 2>/dev/null | grep -qxF -- "$1 $2"
}

launch() {
	local name=$1 rd session cwd cmd ids win pane ppid
	rd=$(review_dir "$name")
	session=$rd/session.vim
	cwd=$(jq -r '[.units[] | select(.removed != true) | .dir][0] // empty' "$rd/manifest.json")
	[ -d "$cwd" ] || cwd=$HOME
	cmd="$(editor_cmd) -S $(printf '%q' "$session")"
	ids=$(tmux new-window -d -P -F '#{window_id} #{pane_id}' -n "rv-$name" -c "$cwd")
	win=${ids% *}
	pane=${ids#* }
	wait_until 50 pane_has_text "$pane" || true
	tmux send-keys -t "$pane" -l -- "$cmd"
	tmux send-keys -t "$pane" Enter
	ppid=$(tmux display-message -p -t "$pane" '#{pane_pid}')
	wait_until 150 editor_pid "$ppid" "$session" ||
		die "the editor did not start in window $win; look at that window"
	jq_edit "$rd/manifest.json" '.tmux = {session: $s, window_id: $w, pane_id: $p}' \
		--arg s "$(tmux display-message -p -t "$pane" '#S')" --arg w "$win" --arg p "$pane"
	printf 'opened in tmux window %s (%s:%s), started with: %s\n' \
		"$(tmux display-message -p -t "$pane" '#I')" "$(tmux display-message -p -t "$pane" '#S')" "rv-$name" "$cmd"
}

# --- commands ----------------------------------------------------------------

cmd_open() {
	local name="" index="" check_only=0
	while [ $# -gt 0 ]; do
		case $1 in
		--index) index=$2; shift 2 ;;
		--check-only) check_only=1; shift ;;
		*) name=$1; shift ;;
		esac
	done
	require_review "$name"
	need git
	need jq
	local rd m
	rd=$(review_dir "$name")
	m=$rd/manifest.json
	if [ -n "$index" ]; then
		[ -f "$index" ] || die "no such index file: $index"
		jq_edit "$m" '.index = $i' --arg i "$(cd "$(dirname "$index")" && pwd)/$(basename "$index")"
	fi
	compute_tabs "$name" "$rd/tabs.new.tsv"
	write_session "$rd/check-session.vim" "$m" "$rd/tabs.new.tsv"
	headless_check "$rd/check-session.vim"
	if [ "$check_only" = 1 ]; then
		print_index "$rd/tabs.new.tsv" "$rd/tabs.tsv"
		return 0
	fi
	if [ -n "$(jq -r '.tmux.window_id // empty' "$m")" ]; then
		cmd_close "$name" || die "close the open review first"
	fi
	[ ! -f "$rd/tabs.tsv" ] || mv "$rd/tabs.tsv" "$rd/tabs.prev.tsv"
	mv "$rd/tabs.new.tsv" "$rd/tabs.tsv"
	write_session "$rd/session.vim" "$m" "$rd/tabs.tsv"
	if [ -z "${TMUX:-}" ]; then
		printf 'not inside tmux; start it yourself with:\n  %s -S %q\n' "$(editor_cmd)" "$rd/session.vim"
	else
		need tmux
		launch "$name"
	fi
	echo
	print_index "$rd/tabs.tsv" "$rd/tabs.prev.tsv"
}

cmd_index() {
	require_review "${1:-}"
	local tabs
	tabs="$(review_dir "$1")/tabs.tsv"
	[ -f "$tabs" ] || die "$1 has not been opened yet"
	print_index "$tabs" "$(review_dir "$1")/tabs.prev.tsv"
}

cmd_status() {
	if [ -z "${1:-}" ]; then
		[ -d "$STATE_HOME" ] || { echo "no reviews"; return 0; }
		local d
		for d in "$STATE_HOME"/*/manifest.json; do
			[ -f "$d" ] || continue
			jq -r '"\(.name)  units=\([.units[] | select(.removed != true)] | length)  window=\(.tmux.window_id // "-")"' "$d"
		done
		return 0
	fi
	require_review "$1"
	local m label dir created branch n
	m=$(manifest_of "$1")
	jq -r '"review \(.name)  index=\(.index // "-")  window=\(.tmux.window_id // "-")"' "$m"
	while IFS=$'\t' read -r label dir created branch; do
		if [ -d "$dir" ]; then
			n=$(git -C "$dir" status --porcelain | wc -l)
			printf '  %s  %s  branch=%s  created=%s  changed=%s\n' "$label" "$dir" "${branch:--}" "$created" "$n"
		else
			printf '  %s  %s  (gone)\n' "$label" "$dir"
		fi
	done < <(jq -r '.units[] | select(.removed != true) | [.label, .dir, (.created|tostring), (.branch // "")] | @tsv' "$m")
}

cmd_export_diffs() {
	local name=${1:-} out=${2:-}
	[ -n "$name" ] && [ -n "$out" ] || die "usage: export-diffs NAME OUTDIR [LABEL:PATH...]"
	shift 2
	require_review "$name"
	local rd m tabs label dir base target pick p st tracked untracked file
	rd=$(review_dir "$name")
	m=$rd/manifest.json
	tabs=$rd/tabs.tsv
	[ -f "$tabs" ] || die "$name has not been opened yet"
	mkdir -p "$out"
	local -A want=()
	for pick in "$@"; do
		[[ $pick == *:* ]] || die "expected LABEL:PATH, got $pick"
		want["$pick"]=1
	done
	while IFS=$'\t' read -r label dir base target; do
		tracked=()
		untracked=()
		while IFS=$'\t' read -r st p old; do
			[ "$old" != - ] || old=""
			[ $# -eq 0 ] || [ -n "${want[$label:$p]+x}" ] || continue
			if [ "$st" = A ] && [ -z "$target" ] &&
				! git -C "$dir" ls-files --error-unmatch -- "$p" >/dev/null 2>&1; then
				untracked+=("$p")
			else
				tracked+=("$p")
				[ -z "$old" ] || tracked+=("$old")
			fi
		done < <(awk -F '\t' -v l="$label" '!/^#/ && $2 == l && $4 != 1 {
			print $3 "\t" $5 "\t" ($6 == "" ? "-" : $6) }' "$tabs")
		[ ${#tracked[@]} -gt 0 ] || [ ${#untracked[@]} -gt 0 ] || continue
		file=$out/$label.diff
		{
			if [ ${#tracked[@]} -gt 0 ]; then
				if [ -n "$target" ]; then
					git -C "$dir" diff -M "$base" "$target" -- "${tracked[@]}"
				else
					git -C "$dir" diff "$base" -- "${tracked[@]}"
				fi
			fi
			for p in ${untracked[@]+"${untracked[@]}"}; do
				git -C "$dir" diff --no-index -- /dev/null "$p" || true
			done
		} >"$file"
		printf 'wrote %s (%s files)\n' "$file" $((${#tracked[@]} + ${#untracked[@]}))
	done < <(jq -r '.units[] | select(.removed != true) | [.label, .dir, (.base // "HEAD"), (.target // "")] | @tsv' "$m")
}

cmd_close() {
	require_review "${1:-}"
	local rd m win pane ppid
	rd=$(review_dir "$1")
	m=$rd/manifest.json
	win=$(jq -r '.tmux.window_id // empty' "$m")
	pane=$(jq -r '.tmux.pane_id // empty' "$m")
	if [ -z "$win" ]; then
		echo "$1 is not open"
		return 0
	fi
	if ! pane_in_window "$win" "$pane"; then
		jq_edit "$m" '.tmux = null'
		echo "window $win is already gone"
		return 0
	fi
	ppid=$(tmux display-message -p -t "$pane" '#{pane_pid}')
	[ -n "$ppid" ] || die "could not read the shell of pane $pane"
	if editor_pid "$ppid" "$rd/session.vim" >/dev/null; then
		tmux send-keys -t "$pane" Escape
		tmux send-keys -t "$pane" -l ':qa'
		tmux send-keys -t "$pane" Enter
		if ! wait_until 50 pane_idle "$ppid"; then
			warn "the editor in window $win did not quit: it has unsaved changes or is busy. Save or discard them there, then close again."
			return 3
		fi
	fi
	if ! pane_idle "$ppid"; then
		warn "window $win is running another program; left it open"
		jq_edit "$m" '.tmux = null'
		return 4
	fi
	pane_in_window "$win" "$pane" && tmux kill-window -t "$win"
	jq_edit "$m" '.tmux = null'
	echo "closed window $win"
}

# teardown_plan NAME: one line per unit, "remove" or "keep"/"skip" with why.
teardown_plan() {
	local m label dir repo branch start created tip changed size
	m=$(manifest_of "$1")
	while IFS=$'\t' read -r label dir repo branch start created; do
		if [ "$created" != true ]; then
			printf 'keep\t%s\t%s\tnot made by prepare\n' "$label" "$dir"
			continue
		fi
		tip=$(git -C "$repo" rev-parse --verify -q "refs/heads/$branch" || true)
		if [ -n "$tip" ] && [ "$tip" != "$start" ]; then
			printf 'skip\t%s\t%s\tbranch %s has commits beyond %s\n' "$label" "$dir" "$branch" "${start:0:12}"
			continue
		fi
		if [ ! -d "$dir" ]; then
			printf 'remove\t%s\t%s\tworktree already gone; delete branch %s\n' "$label" "$dir" "$branch"
			continue
		fi
		changed=$(git -C "$dir" status --porcelain --ignored | wc -l)
		size=$(cd "$dir" && git ls-files -z --others | du -c -m --files0-from=- 2>/dev/null | tail -n 1 | cut -f 1)
		size=${size:-0}
		if [ "$size" -gt "$MAX_BACKUP_MB" ]; then
			printf 'skip\t%s\t%s\tuntracked and ignored files take %s MB (limit %s)\n' "$label" "$dir" "$size" "$MAX_BACKUP_MB"
			continue
		fi
		printf 'remove\t%s\t%s\t%s changed or untracked entries backed up, then worktree and branch %s removed\n' \
			"$label" "$dir" "$changed" "$branch"
	# Every field is non-empty: read collapses empty tab-separated fields.
	done < <(jq -r '.units[] | select(.removed != true)
		| [.label, .dir, .repo, (if (.branch // "") == "" then "-" else .branch end),
		   .start_sha, (.created|tostring)] | @tsv' "$m")
}

cmd_teardown() {
	local name="" yes=0
	while [ $# -gt 0 ]; do
		case $1 in
		--yes) yes=1; shift ;;
		*) name=$1; shift ;;
		esac
	done
	require_review "$name"
	local rd m plan
	rd=$(review_dir "$name")
	m=$rd/manifest.json
	plan=$(teardown_plan "$name")
	printf 'teardown plan for %s:\n' "$name"
	[ -z "$(jq -r '.tmux.window_id // empty' "$m")" ] || echo "  close    the review window first"
	printf '%s\n' "$plan" | awk -F '\t' 'NF { printf "  %-7s  %-12s  %s\n            %s\n", $1, $2, $3, $4 }'
	if [ "$yes" != 1 ]; then
		echo "plan only; nothing changed. Run again with --yes after the user approves."
		return 0
	fi
	cmd_close "$name" || die "could not close the review window; nothing removed"
	local bk action label dir reason repo branch tip
	bk=$rd/backup-$(date +%Y%m%dT%H%M%S)
	mkdir -p "$bk"
	while IFS=$'\t' read -r action label dir reason; do
		[ "$action" = remove ] || continue
		IFS=$'\t' read -r repo branch < <(jq -r --arg l "$label" \
			'.units[] | select(.label == $l) | [.repo, .branch] | @tsv' "$m")
		tip=$(git -C "$repo" rev-parse --verify -q "refs/heads/$branch" || true)
		printf '%s\t%s\t%s\n' "$label" "$branch" "${tip:-gone}" >>"$bk/branches.tsv"
		if [ -d "$dir" ]; then
			git -C "$dir" diff --binary HEAD >"$bk/$label.patch"
			(cd "$dir" && git ls-files -z --others | tar --null -T - -cf "$bk/$label-untracked.tar")
			git -C "$repo" worktree remove --force "$dir"
		fi
		[ -z "$tip" ] || git -C "$repo" branch -D -q "$branch"
		jq_edit "$m" '(.units[] | select(.label == $l)).removed = true' --arg l "$label"
		printf 'removed %s  (backup: %s)\n' "$label" "$bk/$label.patch"
	done <<<"$plan"
	git -C "$(jq -r '.units[0].repo' "$m")" worktree prune
	echo "backups kept in $bk"
}

main() {
	[ $# -gt 0 ] || { usage; exit 2; }
	local cmd=$1
	shift
	case $cmd in
	prepare) cmd_prepare "$@" ;;
	add) cmd_add "$@" ;;
	open) cmd_open "$@" ;;
	index) cmd_index "$@" ;;
	status) cmd_status "$@" ;;
	export-diffs) cmd_export_diffs "$@" ;;
	close) cmd_close "$@" ;;
	teardown) cmd_teardown "$@" ;;
	-h | --help | help) usage ;;
	*) usage; exit 2 ;;
	esac
}

main "$@"

#!/usr/bin/env bash
# Tests for dotfiles.sh: each test gets a fresh temp $HOME and a local bare repo as remote.
# Run: bash test.sh

set -uo pipefail

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/dotfiles.sh"
ROOT="$(mktemp -d)"
trap 'rm -rf "$ROOT"' EXIT
FAILED=0

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export GIT_CONFIG_NOSYSTEM=1 GIT_PAGER=cat

# notify-send prints instead of showing real notifications
mkdir "$ROOT/bin"
printf '#!/bin/sh\necho "notify: $2"\n' >"$ROOT/bin/notify-send"
chmod +x "$ROOT/bin/notify-send"
export PATH="$ROOT/bin:$PATH"

# ----- HELPERS ----------------------------------------------------------------

# New machine: fresh $HOME, same remote
new_home() {
	HOME="$(mktemp -d "$ROOT/home.XXX")"
	export HOME
	git config --global user.name test
	git config --global user.email test@test
	cd "$HOME"
}

# Run dotfiles with stdin answers, one per line
dot() {
	local answers="$1"
	shift
	printf '%b' "$answers" | "$SCRIPT" "$@"
}

# Set up this machine's repository
init_repo() { dot "$REMOTE\n" init >/dev/null; }

# Write the conf, one line per argument, after the conf's own line (as "dotfiles edit" does)
conf() { mkdir -p .config && printf '%s\n' .config/dotfiles.conf "$@" >.config/dotfiles.conf; }

remote_files() { git --git-dir="$REMOTE" ls-tree -r --name-only master; }

run() {
	REMOTE="$(mktemp -d "$ROOT/remote.XXX")"
	git init -q --bare "$REMOTE"
	new_home
	(set -e; "$1") >"$ROOT/log" 2>&1 # not in an if: that would disable set -e
	if (($? == 0)); then
		echo "ok   $1"
	else
		echo "FAIL $1"
		sed 's/^/     /' "$ROOT/log"
		FAILED=$((FAILED + 1))
	fi
}

# ----- TESTS ------------------------------------------------------------------

init_sets_up_then_changes_the_url() {
	[[ $(dot "$REMOTE\n" init) == *"Now syncing with $REMOTE."* ]]
	[[ $(dot "\n" init) == "Syncing with $REMOTE, Enter keeps it."*"Now syncing with $REMOTE."* ]] # Enter keeps the URL
	local other="$ROOT/other.git"
	git init -q --bare "$other"
	dot "$other\n" init >/dev/null
	touch .zshrc
	conf .zshrc
	dot "y\n" push
	[[ $(git --git-dir="$other" ls-tree -r --name-only master) == *.zshrc* && -z $(remote_files 2>/dev/null) ]]
}

init_needs_a_url_on_a_new_machine() {
	local out
	out="$(dot "\n" init 2>&1)" && return 1 # must fail
	[[ $out == *"No URL given, nothing was changed."* && ! -d .local/share/dotfiles ]]
}

init_runs_auto_at_login() {
	init_repo
	grep -qx "Exec=$SCRIPT auto" .config/autostart/dotfiles.desktop
}

push_and_pull_need_init_first() {
	local cmd
	for cmd in push pull auto; do
		[[ $(dot "" $cmd 2>&1) == *"run 'dotfiles init' first"* ]] || return 1
	done
}

edit_creates_a_commented_conf() {
	EDITOR=true dot "" edit # no URL asked: edit doesn't need the repository
	grep -q '^# Paths to sync' .config/dotfiles.conf
	grep -qx '.config/dotfiles.conf' .config/dotfiles.conf
	grep -qx 'login = notify' .config/dotfiles.conf
}

push_never_sends_all_of_home() {
	touch .zshrc
	mkdir -p .config && printf '# only excludes\n!.bashrc\n' >.config/dotfiles.conf
	init_repo
	local out
	out="$(dot "y\n" push 2>&1)" && return 1 # must fail
	[[ $out == *"No paths to sync yet"* && -z $(git --git-dir="$REMOTE" branch) ]]
}

push_syncs_listed_paths_except_excluded() {
	mkdir -p .config/app && touch .zshrc .config/app/a .config/app/secret .bashrc
	conf '# comment' '' .zshrc .config/app/ '!.config/app/secret'
	init_repo
	dot "y\n" push
	[[ $(remote_files) == $'.config/app/a\n.config/dotfiles.conf\n.zshrc\nREADME.md' ]]
}

push_aborts_when_a_path_is_missing() {
	touch .zshrc
	conf .zshrc .typo
	local out
	init_repo
	out="$(dot "y\n" push 2>&1)" && return 1 # must fail
	[[ $out == *"'.typo' did not match"* ]]
	[[ -z $(git --git-dir="$REMOTE" branch) ]]
}

push_untracks_removed_lines_and_keeps_files() {
	touch .zshrc .bashrc
	conf .zshrc .bashrc
	init_repo
	dot "y\n" push
	conf .zshrc
	dot "y\n" push
	[[ $(remote_files) == $'.config/dotfiles.conf\n.zshrc\nREADME.md' ]]
	[[ -f .bashrc ]]
}

push_retries_after_a_failure() {
	touch .zshrc
	conf .zshrc
	chmod -R a-w "$REMOTE/objects"
	local out
	init_repo
	out="$(dot "y\n" push 2>&1)" || true
	chmod -R u+w "$REMOTE/objects"
	[[ $out == *"failed to push"* && -z $(git --git-dir="$REMOTE" branch) ]]
	[[ $(dot "y\n" push) == *"Pushed."* ]] # the retry pushes the same changes
	[[ $(remote_files) == $'.config/dotfiles.conf\n.zshrc\nREADME.md' ]]
}

push_commits_new_modified_and_deleted_files() {
	mkdir -p .config/app && echo 1 >.config/app/a && echo 1 >.config/app/b
	conf .config/app
	init_repo
	dot "y\n" push
	echo 2 >.config/app/a && rm .config/app/b && touch .config/app/c
	dot "y\n" push
	[[ $(remote_files) == $'.config/app/a\n.config/app/c\n.config/dotfiles.conf\nREADME.md' ]]
	[[ $(git --git-dir="$REMOTE" show master:.config/app/a) == 2 ]]
}

push_names_the_commit_after_the_machine() {
	touch .zshrc
	conf .zshrc
	init_repo
	dot "y\n" push
	[[ $(git --git-dir="$REMOTE" log -1 --format=%s master) == "Update dotfiles from $HOSTNAME" ]]
}

push_cancelled_pushes_nothing() {
	touch .zshrc
	conf .zshrc
	init_repo
	dot "n\n" push
	[[ -z $(git --git-dir="$REMOTE" branch) ]]
}

push_already_up_to_date_asks_nothing() {
	touch .zshrc
	conf .zshrc
	init_repo
	dot "y\n" push
	[[ $(dot "" push) == "Already up to date." ]]
}

push_warns_before_overwriting_unpulled_changes() {
	echo a >.zshrc
	conf .zshrc
	init_repo
	dot "y\n" push
	local first="$HOME"
	new_home
	init_repo
	dot "y\n" pull
	echo b >.zshrc
	dot "y\n" push # the other machine pushes
	HOME="$first" && cd "$HOME"
	echo c >.zshrc
	[[ $(dot "n\n" push 2>&1) == *"overwrite"* ]]
	[[ $(git --git-dir="$REMOTE" show master:.zshrc) == b ]]
}

pull_warns_before_overwriting_unpushed_changes() {
	echo a >.zshrc
	conf .zshrc
	init_repo
	dot "y\n" push
	local first="$HOME"
	new_home
	init_repo
	dot "y\n" pull
	echo b >.zshrc
	dot "y\n" push # the other machine pushes
	HOME="$first" && cd "$HOME"
	[[ $(dot "n\n" pull 2>&1) != *"also changed here"* ]] # no local change: no warning
	echo c >.zshrc
	[[ $(dot "n\n" pull 2>&1) == *"also changed here"* && $(cat .zshrc) == c ]]
}

pull_keeps_local_changes_to_files_the_remote_did_not_change() {
	echo a >.zshrc && echo a >.bashrc
	conf .zshrc .bashrc
	init_repo
	dot "y\n" push
	local first="$HOME"
	new_home
	init_repo
	dot "y\n" pull
	echo b >.zshrc
	dot "y\n" push # the other machine changes .zshrc
	HOME="$first" && cd "$HOME"
	echo c >.bashrc # this machine changes .bashrc
	dot "y\n" pull
	[[ $(cat .zshrc) == b && $(cat .bashrc) == c ]]
	[[ $(dot "y\n" push 2>&1) != *"overwrite"* ]]
	[[ $(git --git-dir="$REMOTE" show master:.zshrc) == b && $(git --git-dir="$REMOTE" show master:.bashrc) == c ]]
}

push_works_when_git_defaults_to_main() {
	git config --global init.defaultBranch main
	touch .zshrc
	conf .zshrc
	init_repo
	dot "y\n" push
	[[ $(remote_files) == $'.config/dotfiles.conf\n.zshrc\nREADME.md' ]]
}

pull_restores_files_on_new_machine() {
	echo mine >.zshrc
	conf .zshrc
	init_repo
	dot "y\n" push
	new_home
	echo preset >.zshrc
	init_repo
	dot "y\n" pull
	[[ $(cat .zshrc) == mine ]]
	grep -qx .zshrc .config/dotfiles.conf
}

pull_cancelled_changes_nothing() {
	echo mine >.zshrc
	conf .zshrc
	init_repo
	dot "y\n" push
	new_home
	echo preset >.zshrc
	init_repo
	dot "n\n" pull
	[[ $(cat .zshrc) == preset ]]
}

pull_already_up_to_date_asks_nothing() {
	touch .zshrc
	conf .zshrc
	init_repo
	dot "y\n" push
	[[ $(dot "" pull) == "Already up to date." ]]
}

pull_keeps_files_no_longer_tracked() {
	touch .zshrc .bashrc
	conf .zshrc .bashrc
	init_repo
	dot "y\n" push
	local first="$HOME"
	new_home
	init_repo
	dot "y\n" pull
	conf .zshrc
	dot "y\n" push
	HOME="$first" && cd "$HOME"
	dot "y\n" pull
	[[ -f .bashrc ]]
	[[ $(git --git-dir="$HOME/.local/share/dotfiles" ls-files) == $'.config/dotfiles.conf\n.zshrc\nREADME.md' ]]
	[[ $(dot "" push) == "Already up to date." ]] # in sync: no overwrite warning
}

# This machine syncs .zshrc and .bashrc with the login action given, then another machine changes .zshrc
other_machine_changes_zshrc() {
	echo a >.zshrc && echo a >.bashrc
	conf .zshrc .bashrc "login = $1"
	init_repo
	dot "y\n" push
	local first="$HOME"
	new_home
	init_repo
	dot "y\n" pull
	echo b >.zshrc
	dot "y\n" push
	HOME="$first" && cd "$HOME"
}

auto_pulls_and_notifies_when_nothing_overlaps() {
	other_machine_changes_zshrc pull
	echo c >.bashrc # a local change to another file
	[[ $(dot "" auto) == "notify: Pulled 1 file(s): .zshrc" ]]
	[[ $(cat .zshrc) == b && $(cat .bashrc) == c ]]
	[[ $(dot "" pull) == "Already up to date." && -z $(dot "" auto) ]]
}

auto_only_notifies_when_a_change_overlaps() {
	other_machine_changes_zshrc pull
	echo c >.zshrc
	[[ $(dot "" auto) == "notify: Not pulled, some of the 1 file(s) the remote changed"* && $(cat .zshrc) == c ]]
	[[ $(dot "n\n" pull) == *"Changes to your local files"* ]] # still to review
}

auto_only_notifies_in_notify_mode() {
	other_machine_changes_zshrc notify
	[[ $(dot "" auto) == "notify: The remote changed 1 file(s)"* && $(cat .zshrc) == a ]]
}

auto_does_nothing_when_off() {
	other_machine_changes_zshrc off
	[[ -z $(dot "" auto) && $(cat .zshrc) == a ]]
	conf .zshrc .bashrc # no login line: off too
	[[ -z $(dot "" auto) && $(cat .zshrc) == a ]]
}

auto_notifies_an_unknown_login_action() {
	other_machine_changes_zshrc typo
	[[ $(dot "" auto) == "notify: Unknown login action 'typo'"* && $(cat .zshrc) == a ]]
}

auto_never_overwrites_files_on_a_new_machine() {
	echo mine >.zshrc
	conf .zshrc
	init_repo
	dot "y\n" push
	new_home
	echo preset >.zshrc
	conf .zshrc "login = pull"
	init_repo
	[[ $(dot "" auto) == "notify: Not pulled"* && $(cat .zshrc) == preset ]]
}

push_adds_a_readme() {
	touch .zshrc
	conf .zshrc
	init_repo
	dot "y\n" push
	[[ ! -e README.md ]]
	git --git-dir="$REMOTE" show master:README.md | grep -q 'dotfiles pull'
}

pull_never_writes_the_readme() {
	touch .zshrc
	conf .zshrc
	init_repo
	dot "y\n" push
	new_home
	init_repo
	dot "y\n" pull
	[[ -f .zshrc && ! -e README.md ]]
	[[ $(dot "" push) == "Already up to date." ]]
}

# ----- RUN --------------------------------------------------------------------

run init_sets_up_then_changes_the_url
run init_needs_a_url_on_a_new_machine
run init_runs_auto_at_login
run push_and_pull_need_init_first
run edit_creates_a_commented_conf
run push_syncs_listed_paths_except_excluded
run push_aborts_when_a_path_is_missing
run push_never_sends_all_of_home
run push_untracks_removed_lines_and_keeps_files
run push_retries_after_a_failure
run push_commits_new_modified_and_deleted_files
run push_names_the_commit_after_the_machine
run push_cancelled_pushes_nothing
run push_already_up_to_date_asks_nothing
run push_warns_before_overwriting_unpulled_changes
run pull_warns_before_overwriting_unpushed_changes
run pull_keeps_local_changes_to_files_the_remote_did_not_change
run push_works_when_git_defaults_to_main
run pull_restores_files_on_new_machine
run pull_cancelled_changes_nothing
run pull_already_up_to_date_asks_nothing
run pull_keeps_files_no_longer_tracked
run auto_pulls_and_notifies_when_nothing_overlaps
run auto_only_notifies_when_a_change_overlaps
run auto_only_notifies_in_notify_mode
run auto_does_nothing_when_off
run auto_notifies_an_unknown_login_action
run auto_never_overwrites_files_on_a_new_machine
run push_adds_a_readme
run pull_never_writes_the_readme

((FAILED == 0)) && echo "All tests passed." || { echo "$FAILED test(s) failed."; exit 1; }

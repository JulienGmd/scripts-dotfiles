#!/usr/bin/env bash
# Sync dotfiles with a bare git repository whose work tree is $HOME.
# What to sync and what to do at login are in ~/.config/dotfiles.conf (open it with: dotfiles edit).
# Last write wins: push overwrites the remote, pull overwrites the local files the remote changed (both ask first).

set -euo pipefail

REPO="$HOME/.local/share/dotfiles"
CONF="$HOME/.config/dotfiles.conf"
BRANCH="master"

# ----- HELPERS ----------------------------------------------------------------

# Colored output when stdout and stderr are terminals, unless NO_COLOR is set (https://no-color.org)
GREEN="" YELLOW="" RED="" RESET=""
[[ ! -t 1 || ! -t 2 || -n ${NO_COLOR:-} ]] || GREEN=$'\e[32m' YELLOW=$'\e[33m' RED=$'\e[31m' RESET=$'\e[0m'

# Print each argument on its own line
info() { printf '%s\n' "$@"; }
success() { printf "$GREEN%s$RESET\n" "$@"; }
warn() { printf "$YELLOW%s$RESET\n" "$@" >&2; }
error() { printf "$RED%s$RESET\n" "$@" >&2; }
die() { error "$@"; exit 1; }

# Run a command with its messages in red if it fails, in yellow (warnings) if it succeeds. Keeps its output and exit status.
run() {
	local err status=0
	{ err="$("$@" 2>&1 >&3)" || status=$?; } 3>&1
	[[ -z $err ]] || if ((status)); then error "$err"; else warn "$err"; fi
	return "$status"
}

# Ask a yes/no question, yes by default. "d" runs the git diff given after the question, then asks again.
confirm() {
	local answer
	while read -rp "$1 [Y/n/d=diff] " answer; do
		case $answer in
		"" | y | Y) return 0 ;;
		d | D) g diff "${@:2}" ;;
		*) return 1 ;;
		esac
	done
	return 1
}

# Run git on the dotfiles repository, from $HOME so paths are relative to it
g() { git -C "$HOME" --git-dir="$REPO" --work-tree="$HOME" "$@"; }

# Git's id for an empty folder, to compare with when there is no commit yet
empty_tree() { git hash-object -t tree /dev/null; }

need_repo() { [[ -d $REPO ]] || die "No repository set up yet: run 'dotfiles init' first."; }

# Download the remote's files into FETCH_HEAD. Returns 1 if the remote has none yet.
fetch() {
	# Exit status: 2 = empty, other non-zero = unreachable (git prints why)
	run g ls-remote --exit-code origin "$BRANCH" >/dev/null || { (($? == 2)) && return 1; exit 1; }
	run g fetch -q origin "$BRANCH" || exit 1 # explicit: callers test fetch, which disables set -e
}

# ----- COMMANDS ---------------------------------------------------------------

# Set up the repository and "dotfiles auto" at login, or change the URL when already set up
cmd_init() {
	local url current=""
	if [[ -d $REPO ]]; then
		current="$(g remote get-url origin)"
		info "Syncing with $current, Enter keeps it."
	else
		info "Create an empty repository first if you don't have one."
	fi
	read -rp "Repository URL (e.g. git@github.com:you/dotfiles.git): " url || true
	url="${url:-$current}"
	[[ -n $url ]] || die "No URL given, nothing was changed."

	# Exit status: 0 = has commits, 2 = empty, other = unreachable (git prints why)
	run git ls-remote --exit-code "$url" >/dev/null || (($? == 2)) || exit 1

	[[ -d $REPO ]] || git init -q --bare -b "$BRANCH" "$REPO"
	g config remote.origin.url "$url"
	success "Now syncing with $url."

	# The desktop's autostart folder runs it at login, the conf's login line says what it does
	local file="$HOME/.config/autostart/dotfiles.desktop"
	mkdir -p "$(dirname "$file")"
	cat >"$file" <<EOF
[Desktop Entry]
Type=Application
Name=dotfiles
Exec=$(realpath -s "$0") auto
EOF
}

cmd_edit() {
	if [[ ! -f $CONF ]]; then
		mkdir -p "$(dirname "$CONF")"
		cat >"$CONF" <<'EOF'
# Paths to sync, relative to ~, one per line. Prefix with ! to exclude.
# Example:
#   .zshrc
#   .config/niri/
#   !.config/niri/noctalia.kdl

# At login, when the remote has changes:
#   notify  send a notification
#   pull    pull them and notify, or only notify if one of them also changed here
#   off     do nothing
login = notify

# Keep this line, or this list won't reach your other machines
.config/dotfiles.conf
EOF
	fi
	"${VISUAL:-${EDITOR:-nano}}" "$CONF"
}

cmd_push() {
	need_repo

	# The conf as git pathspecs: comments, blank lines and the login line dropped, "!path" turned into the exclusion ":!path"
	local specs=""
	[[ ! -f $CONF ]] || specs="$(sed -E '/^\s*(#|$)/d; /^\s*login\s*=/d; s/^!/:!/' "$CONF")"
	# Excludes alone would mean "all of ~": require at least one path
	grep -qv -e '^:!' -e '^$' <<<"$specs" || die "No paths to sync yet: run 'dotfiles edit' to list them."

	# Track exactly the listed paths, so paths removed from the conf stop being tracked.
	# A path that doesn't exist makes git add fail, so nothing is pushed.
	g read-tree --empty
	run g add --pathspec-from-file=- <<<"$specs"

	# Commit a generated README without writing it to ~
	local sha
	sha="$(make_readme | g hash-object -w --stdin)"
	g update-index --add --cacheinfo "100644,$sha,README.md"

	# Compare with the remote's files (none if it's empty)
	local remote parent=()
	if fetch; then remote=FETCH_HEAD parent=(-p FETCH_HEAD); else remote="$(empty_tree)"; fi
	g diff --cached --quiet "$remote" && { info "Already up to date."; return; }

	# The remote has commits we don't have: another machine pushed and we didn't pull
	if [[ $remote == FETCH_HEAD ]] && ! g merge-base --is-ancestor FETCH_HEAD HEAD 2>/dev/null; then
		warn "Warning: the remote has changes you haven't pulled, pushing will overwrite them."
	fi
	info "Changes to the remote:"
	g --no-pager diff --cached --compact-summary "$remote"
	confirm "Push these changes?" --cached "$remote" || { info "Cancelled, nothing was pushed."; return; }

	# Commit on top of the remote's history, so the push never needs --force
	local commit
	commit="$(run g commit-tree "$(g write-tree)" "${parent[@]}" -m "Update dotfiles from $HOSTNAME")"
	run g push -q origin "$commit:refs/heads/$BRANCH"
	g update-ref HEAD "$commit" # remember what was pushed
	success "Pushed."
}

# The remote's README: how to install these dotfiles
make_readme() {
	# The owner in git@host:owner/repo.git or https://host/owner/repo
	local owner
	owner="$(g remote get-url origin | sed -E 's#.*[:/]([^/]+)/[^/]+$#\1#')"
	echo "# $owner's Dotfiles"
	cat <<'EOF'

Synced with [dotfiles](https://github.com/JulienGmd/scripts-dotfiles), a single bash script: no symlinks, no framework.

## Install on a new machine

```sh
curl -fsSL --create-dirs https://raw.githubusercontent.com/JulienGmd/scripts-dotfiles/master/dotfiles.sh -o ~/.local/bin/dotfiles
chmod +x ~/.local/bin/dotfiles
dotfiles init   # give it this repository's URL
dotfiles pull
```
EOF
}

cmd_pull() {
	need_repo
	fetch || { info "The remote has no dotfiles yet, nothing to pull."; return; }

	local files=()
	g read-tree FETCH_HEAD # put the remote's files in the index, to compare them with the local ones
	mapfile -d '' -t files < <(remote_changes)
	((${#files[@]})) || { g reset -q --soft FETCH_HEAD; info "Already up to date."; return; }

	! has_local_changes "${files[@]}" || warn "Warning: some of these files also changed here, pulling will overwrite those changes."
	info "Changes to your local files:"
	g --no-pager diff -R --compact-summary -- "${files[@]}" # -R: from local to remote
	confirm "Pull these changes?" -R --src-prefix=remote/ --dst-prefix=local/ -- "${files[@]}" || { info "Cancelled, nothing was pulled."; return; }
	g checkout-index -fu -- "${files[@]}" # write the remote's files: never deletes any
	g reset -q --soft FETCH_HEAD # remember what was pulled
	success "Pulled."
}

# Notify of or pull the remote's changes, as the conf's login line says (off without one)
cmd_auto() {
	need_repo
	local mode=""
	[[ ! -f $CONF ]] || mode="$(sed -nE 's/^\s*login\s*=\s*(\S+)\s*$/\1/p' "$CONF")"
	case $mode in
	notify | pull) ;;
	off | "") return ;;
	*) notify "Unknown login action '$mode' in $CONF: use notify, pull or off."; return 1 ;;
	esac

	# At login the network may not be up yet: wait for the remote up to a minute
	local i
	for i in {1..12}; do
		g ls-remote origin "$BRANCH" >/dev/null 2>&1 && break
		sleep 5
	done
	fetch || return 0

	local files=()
	g read-tree FETCH_HEAD
	mapfile -d '' -t files < <(remote_changes)
	((${#files[@]})) || { g reset -q --soft FETCH_HEAD; return; }

	if [[ $mode == notify ]]; then
		notify "The remote changed ${#files[@]} file(s): run 'dotfiles pull' to review them."
	elif has_local_changes "${files[@]}"; then
		notify "Not pulled, some of the ${#files[@]} file(s) the remote changed also changed here: run 'dotfiles pull' to review them."
	else
		g checkout-index -fu -- "${files[@]}"
		g reset -q --soft FETCH_HEAD
		notify "Pulled ${#files[@]} file(s): ${files[*]}"
	fi
}

# The files the remote changed since the last push or pull (all of them on a new machine) that differ locally, NUL-separated
remote_changes() {
	local since files=()
	since="$(g rev-parse -q --verify HEAD || empty_tree)"
	# README.md is generated by push, it stays out of ~
	mapfile -d '' -t files < <(g diff -z --name-only --diff-filter=d "$since" FETCH_HEAD -- ':!README.md')
	((${#files[@]} == 0)) || g diff -z --name-only -- "${files[@]}"
}

# Whether one of these files changed here since the last push or pull. On a new machine, any existing file counts.
has_local_changes() {
	local file synced
	for file in "$@"; do
		[[ -e $HOME/$file ]] || continue
		synced="$(g rev-parse -q --verify "HEAD:$file")" || return 0
		[[ $(g hash-object "$HOME/$file") == "$synced" ]] || return 0
	done
	return 1
}

# A desktop notification, or stdout without one (e.g. no graphical session)
notify() { notify-send dotfiles "$1" 2>/dev/null || info "$1"; }

cmd_help() {
	cat <<EOF
Sync your dotfiles with a git repository.

Usage: dotfiles COMMAND

Commands:
  init   Set up the repository once per machine, or change its URL
  edit   Edit the list of paths to sync and the login action (~/.config/dotfiles.conf)
  push   Commit and push the listed paths
  pull   Apply the remote files locally
  auto   Run at login: notify of the remote's changes, or pull them and notify
  help   Show this help
EOF
}

# ----- MAIN -------------------------------------------------------------------

command -v git >/dev/null || die "git is required: install it first."

case ${1:-help} in
init) cmd_init ;;
edit) cmd_edit ;;
push) cmd_push ;;
pull) cmd_pull ;;
auto) cmd_auto ;;
help | -h | --help) cmd_help ;;
*) error "Unknown command '$1'."; cmd_help >&2; exit 1 ;;
esac

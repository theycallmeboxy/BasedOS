# Syntax check of every shell script in the repo (tools/wsl/build.sh runs it first): the ones that
# run under /bin/sh (BusyBox ash on the device, stock's or WSL's sh for the tools) with dash, which
# is stricter than BusyBox ash; the ones that ask for bash with bash. Every tracked file whose first
# line names a shell is checked, so a new script is too; the sourced files without one are listed.
cd "$(dirname "$0")/../.."
rc=0
check() { # check <shell> <file>
	"$1" -n "$2" || { echo "SYNTAX ($1): $2"; rc=1; }
}
# The repo's files from git, or, where git can't read this checkout (a source tarball, a worktree
# made on Windows seen from WSL), every file outside the build's own folders.
files() {
	git ls-files 2>/dev/null && [ -n "$(git ls-files 2>/dev/null | head -n 1)" ] && return
	find . \( -name .git -o -name out -o -name prepared -o -name work -o -name __pycache__ \) -prune -o -type f -print | sed 's#^\./##'
}
# A line at a time (names have spaces), from a here-document: a pipe would lose rc in a subshell.
list=$(files)
while IFS= read -r f; do
	[ -f "$f" ] || continue
	case "$(head -n 1 "$f" 2>/dev/null)" in
	'#!'*bash*) check bash "$f" ;;
	'#!'*/sh|'#!'*/sh' '*|'#!'*busybox' sh'*|'#!'*/ash*) check dash "$f" ;;
	esac
done <<EOF
$list
EOF
# Sourced, no first line to go by: the device's helpers, and screen.sh (also sourced by
# basedos-setup.sh under stock's /bin/sh, BusyBox ash).
for f in overlay/usr/lib/basedos/functions overlay/usr/share/basedos/stock/screen.sh tools/wsl/needs.sh tools/wsl/syntax.sh; do
	check dash "$f"
done
exit $rc

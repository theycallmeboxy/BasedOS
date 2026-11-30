# Syntax check of every shell script in the repo (tools/wsl/build.sh runs it first): the ones that
# run under /bin/sh (BusyBox ash on the device, stock's or WSL's sh for the tools) with dash, which
# is stricter than BusyBox ash; the ones that ask for bash with bash. Every tracked file whose first
# line names a shell is checked, so a new script is too; the sourced files without one are listed.
cd "$(dirname "$0")/../.."
rc=0
check() { # check <shell> <file>
	"$1" -n "$2" || { echo "SYNTAX ($1): $2"; rc=1; }
}
for f in $(git ls-files 2>/dev/null); do
	[ -f "$f" ] || continue
	case "$(head -n 1 "$f" 2>/dev/null)" in
	'#!'*bash*) check bash "$f" ;;
	'#!'*/sh|'#!'*/sh' '*|'#!'*busybox' sh'*|'#!'*/ash*) check dash "$f" ;;
	esac
done
# Sourced, no first line to go by: the device's helpers, and screen.sh (also sourced by
# basedos-setup.sh under stock's /bin/sh, BusyBox ash).
for f in overlay/usr/lib/basedos/functions overlay/usr/share/basedos/stock/screen.sh tools/wsl/needs.sh tools/wsl/syntax.sh; do
	check dash "$f"
done
# git missing (a source tarball): the list above can't be made.
[ -n "$(git ls-files 2>/dev/null | head -n 1)" ] || { echo "syntax.sh: no git; only the sourced files were checked" >&2; rc=1; }
exit $rc

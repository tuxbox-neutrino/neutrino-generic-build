#!/bin/sh
#
# Unit test for how the build treats an existing libstb-hal checkout:
#   * a checkout on the retired branch stops the build, names the command
#     line that switches it, and is left exactly as it was;
#   * that line, run as printed, makes the build accept the checkout, also
#     when a second remote carries the same branch name;
#   * the line changes nothing when git refuses the switch;
#   * a checkout that already is at the wanted commit is built as it is;
#   * asking for the retired branch by name still builds it;
#   * any other branch is still built as it is, with a note;
#   * a fresh clone lands on the configured branch even while the upstream
#     default is still the retired one, so it never runs into the stop.
#
# The retired branch gets no new commits. A checkout that stays on it would
# otherwise build an outdated library with nothing but a note on stderr.
#
# Everything runs against throwaway repositories and a copy of the makefiles;
# no network, and git reads neither the user's nor the system configuration.
#
# POSIX sh. Exits 0 on success, 1 on any failure.

set -u

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

pass=0
fail=0
ok() { printf 'ok   %s\n' "$1"; pass=$((pass + 1)); }
ko() { printf 'FAIL %s\n' "$1"; printf '     %s\n' "$2"; fail=$((fail + 1)); }

mkdir "$WORK/home" "$WORK/tree"
cp "$ROOT_DIR/Makefile" "$WORK/tree/" || { echo "FAIL cannot copy Makefile"; exit 1; }
cp -r "$ROOT_DIR/make" "$WORK/tree/" || { echo "FAIL cannot copy make/"; exit 1; }

# The suite runs this test from inside make, which exports every project
# variable. A scrubbed environment keeps them out of the nested make, and a
# private HOME keeps the user's git configuration and hooks out of the
# fixtures.
clean_env() {
	env -i PATH="$PATH" HOME="$WORK/home" LC_ALL=C \
		GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null "$@"
}
fgit() {
	clean_env git -c user.name=test -c user.email=test@example.invalid \
		-c commit.gpgsign=false "$@"
}

# An upstream with the retired branch `mpx` as its default and `master` one
# commit ahead of it, and a clone of it, which therefore sits on `mpx`.
make_fixture() {
	rm -rf "$WORK/origin" "$WORK/hal" "$WORK/build"
	mkdir "$WORK/origin"
	fgit -C "$WORK/origin" init -q
	fgit -C "$WORK/origin" symbolic-ref HEAD refs/heads/mpx
	echo one > "$WORK/origin/file"
	fgit -C "$WORK/origin" add file
	fgit -C "$WORK/origin" commit -q -m one
	fgit -C "$WORK/origin" checkout -q -b master
	echo two > "$WORK/origin/file"
	fgit -C "$WORK/origin" commit -q -a -m two
	fgit -C "$WORK/origin" checkout -q mpx
	fgit clone -q "$WORK/origin" "$WORK/hal"
}

# Runs the source sync against the fixture checkout. Output goes to
# $WORK/out, the exit status is returned.
sync_checkout() {
	( cd "$WORK/tree" && clean_env make -s libstb-hal-source-sync \
		LIBSTB_HAL_FORCE=1 LIBSTB_HAL_DIR="$WORK/hal" \
		BUILD_DIR="$WORK/build" "$@" ) > "$WORK/out" 2>&1
}

head_of() { fgit -C "$WORK/hal" rev-parse HEAD; }
branch_of() { fgit -C "$WORK/hal" symbolic-ref --short -q HEAD; }

# --- a checkout on the retired branch stops the build ---------------------
make_fixture
before="$(head_of)"
sync_checkout
rc=$?
if [ "$rc" -ne 0 ]; then
	ok "a checkout on the retired branch stops the build"
else
	ko "a checkout on the retired branch stops the build" "rc=0: $(cat "$WORK/out")"
fi

if grep -q "ERROR.*'mpx'" "$WORK/out" && grep -q "checkout master" "$WORK/out"; then
	ok "the message names the branch and the switch command"
else
	ko "the message names the branch and the switch command" "$(cat "$WORK/out")"
fi

# The command line of the last message, taken from the message itself, so a
# wrong command there fails here.
printed_command() { sed -n 's/^\[libstb-hal\]  *\((cd .*)\)$/\1/p' "$WORK/out"; }
run_printed() {
	cmd="$(printed_command)"
	[ -n "$cmd" ] || return 1
	clean_env sh -c "$cmd" > "$WORK/cmd.log" 2>&1
}

if [ "$(branch_of)" = "mpx" ] && [ "$(head_of)" = "$before" ]; then
	ok "the stopped build leaves the checkout where it was"
else
	ko "the stopped build leaves the checkout where it was" \
		"branch='$(branch_of)' head='$(head_of)' before='$before'"
fi

# --- the printed line switches the checkout --------------------------------
run_printed
cmd_rc=$?
want="$(fgit -C "$WORK/origin" rev-parse master)"
if [ "$cmd_rc" -eq 0 ] && [ "$(branch_of)" = "master" ] && [ "$(head_of)" = "$want" ]; then
	ok "the printed line puts the checkout on master at its tip"
else
	ko "the printed line puts the checkout on master at its tip" \
		"rc=$cmd_rc branch='$(branch_of)' head='$(head_of)' want='$want' cmd: $(printed_command)"
fi

sync_checkout
rc=$?
if [ "$rc" -eq 0 ]; then
	ok "the switched checkout is accepted"
else
	ko "the switched checkout is accepted" "rc=$rc: $(cat "$WORK/out")"
fi

# --- a second remote with the same branch name does not get in the way -----
make_fixture
fgit clone -q "$WORK/origin" "$WORK/other"
fgit -C "$WORK/hal" remote add other "$WORK/other"
fgit -C "$WORK/hal" fetch -q other
fgit -C "$WORK/hal" update-ref refs/remotes/other/master "$(head_of)"
sync_checkout
run_printed
cmd_rc=$?
want="$(fgit -C "$WORK/origin" rev-parse master)"
if [ "$cmd_rc" -eq 0 ] && [ "$(branch_of)" = "master" ] && [ "$(head_of)" = "$want" ]; then
	ok "the printed line works with a second remote that has a master too"
else
	ko "the printed line works with a second remote that has a master too" \
		"rc=$cmd_rc branch='$(branch_of)' head='$(head_of)': $(cat "$WORK/cmd.log")"
fi
rm -rf "$WORK/other"

# --- a switch git refuses changes nothing ----------------------------------
# `file` differs between the two branches, so git will not carry the local
# change over. The line has to stop there and must not move the branch.
make_fixture
before="$(head_of)"
echo mine > "$WORK/hal/file"
sync_checkout
run_printed
cmd_rc=$?
if [ "$cmd_rc" -ne 0 ] && [ "$(branch_of)" = "mpx" ] && [ "$(head_of)" = "$before" ] \
	&& [ "$(cat "$WORK/hal/file")" = "mine" ]; then
	ok "a refused switch leaves branch, commit and local change alone"
else
	ko "a refused switch leaves branch, commit and local change alone" \
		"rc=$cmd_rc branch='$(branch_of)' head='$(head_of)' file='$(cat "$WORK/hal/file")'"
fi

# --- a checkout at the wanted commit is built as it is ---------------------
make_fixture
before="$(head_of)"
sync_checkout LIBSTB_HAL_GIT_REF="$before"
rc=$?
if [ "$rc" -eq 0 ] && [ "$(branch_of)" = "mpx" ] && [ "$(head_of)" = "$before" ]; then
	ok "a checkout on mpx at the wanted commit is built as it is"
else
	ko "a checkout on mpx at the wanted commit is built as it is" \
		"rc=$rc branch='$(branch_of)': $(cat "$WORK/out")"
fi

# --- the retired branch can still be asked for by name --------------------
make_fixture
sync_checkout LIBSTB_HAL_GIT_REF=mpx
rc=$?
if [ "$rc" -eq 0 ] && [ "$(branch_of)" = "mpx" ]; then
	ok "LIBSTB_HAL_GIT_REF=mpx still builds the retired branch"
else
	ko "LIBSTB_HAL_GIT_REF=mpx still builds the retired branch" \
		"rc=$rc branch='$(branch_of)': $(cat "$WORK/out")"
fi

# --- any other branch is built as it is ------------------------------------
make_fixture
fgit -C "$WORK/hal" checkout -q -b mpx.topic
before="$(head_of)"
sync_checkout
rc=$?
if [ "$rc" -eq 0 ] && [ "$(branch_of)" = "mpx.topic" ] && [ "$(head_of)" = "$before" ] \
	&& grep -q "NOTE: source tree is on branch 'mpx.topic'" "$WORK/out"; then
	ok "a checkout on another branch is built as it is, with a note"
else
	ko "a checkout on another branch is built as it is, with a note" \
		"rc=$rc branch='$(branch_of)': $(cat "$WORK/out")"
fi

# --- a fresh clone never lands on the retired branch -----------------------
make_fixture
rm -rf "$WORK/hal"
sync_checkout LIBSTB_HAL_GIT_URL="$WORK/origin"
rc=$?
want="$(fgit -C "$WORK/origin" rev-parse master)"
if [ "$rc" -eq 0 ] && [ "$(branch_of)" = "master" ] && [ "$(head_of)" = "$want" ]; then
	ok "a fresh clone lands on master although the upstream default is mpx"
else
	ko "a fresh clone lands on master although the upstream default is mpx" \
		"rc=$rc branch='$(branch_of)' head='$(head_of)' want='$want': $(cat "$WORK/out")"
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]

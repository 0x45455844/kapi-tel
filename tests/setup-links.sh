#!/bin/sh
# tests/setup-links.sh — setup.sh links the scripts FROM the repo INTO
# $PIBAR_CTL (default ~/.local/bin), as symlinks pointing into the repo,
# and a re-run replaces them instead of failing.
#
# Why links, not copies: the scripts resolve their own directory for
# tune.local and models.list — a copy in ~/.local/bin orphans both beside
# the repo (measured: a copied kapi-up began pulling 35b on :8000 while the
# box's menu and tune file sat unread in the checkout). This test pins the
# link shape so the install cannot quietly go back to `cp`.
#
# Nothing here installs the engine: uname and kapitsa are stubs in a fixture
# bin at the front of PATH, so the engine check sees an installed kapitsa
# and HOME points into the fixture.
#
# setup.sh chmods its own scripts before linking them, so it runs against a
# scratch COPY of the repo scripts — never the real tree. The suite asserts
# the repo sources' modes are unchanged, so the gate cannot mask a missing
# executable bit by fixing it up itself.

set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(dirname -- "$here")
scratch=$(mktemp -d "${TMPDIR:-/tmp}/setup-links.XXXXXX")
scratch=$(CDPATH= cd -- "$scratch" && pwd)   # normalize: $TMPDIR may end in /
trap 'rm -rf "$scratch"' EXIT INT TERM

fails=0
ok() { echo "  ok $*"; }
bad() { echo "  FAIL $*" >&2; fails=$((fails + 1)); }

box=$scratch/box
mkdir -p "$box/bin" "$box/home"

# Scratch copy of the scripts setup.sh operates on (its `here` is its own
# directory, so the copy's links point at the copy, not the repo).
copy=$scratch/repo
mkdir -p "$copy"
cp "$repo/setup.sh" "$copy/setup.sh"
for script in kapi-tel kapi-ctl kapi-up; do cp "$repo/$script" "$copy/$script"; done

# The repo sources' modes must survive the whole suite untouched.
repo_modes() { for script in kapi-tel kapi-ctl kapi-up; do stat -f '%Lp %N' "$repo/$script"; done; }
modes_before=$(repo_modes)

cat >"$box/bin/uname" <<'EOF'
#!/bin/sh
case "${1:-}" in
    -m) printf 'arm64\n' ;;
    *)  printf 'Darwin\n' ;;
esac
EOF
cat >"$box/bin/kapitsa" <<'EOF'
#!/bin/sh
printf 'kapitsa 0.0.0-fake\n'
EOF
chmod +x "$box/bin/"*

scripts="kapi-tel kapi-ctl kapi-up"

check_links() {
    # $1 = the directory the links must land in
    for script in $scripts; do
        link="$1/$script"
        if [ ! -L "$link" ]; then
            bad "$link is not a symlink (a copy would orphan tune.local/models.list)"
            continue
        fi
        target=$(readlink "$link")
        if [ "$target" = "$copy/$script" ]; then
            ok "$script -> $copy/$script"
        else
            bad "$link points at $target, not $copy/$script"
        fi
        [ -x "$link" ] && ok "$script is executable through the link" \
            || bad "$link is not executable"
    done
}

# The caller may carry a PIBAR_CTL of its own. Pre-set one that points into
# the scratch tree: the default runs must NOT inherit it (env -u below), or
# a test run would write links into the caller's real key-command home.
leaked=$scratch/leaked-ctl
export PIBAR_CTL="$leaked"

run_setup() {
    # $1 = extra env assignment (e.g. PIBAR_CTL=...), or "" for none
    if [ -n "$1" ]; then
        env HOME="$box/home" PATH="$box/bin:$PATH" $1 \
            sh "$copy/setup.sh" >"$scratch/out" 2>&1
    else
        env -u PIBAR_CTL HOME="$box/home" PATH="$box/bin:$PATH" \
            sh "$copy/setup.sh" >"$scratch/out" 2>&1
    fi
    return $?
}

# 1. Default home: links land in ~/.local/bin.
run_setup ""
rc=$?
[ "$rc" -eq 0 ] && ok "setup.sh exits 0 (rc=$rc)" \
    || bad "setup.sh exited $rc:
$(sed 's/^/      /' "$scratch/out")"
check_links "$box/home/.local/bin"

# 2. Idempotent: a re-run succeeds and the links are still links into the copy.
run_setup ""
rc=$?
[ "$rc" -eq 0 ] && ok "second run exits 0 (rc=$rc)" \
    || bad "second run exited $rc:
$(sed 's/^/      /' "$scratch/out")"
check_links "$box/home/.local/bin"

# 2b. The inherited PIBAR_CTL never leaked into a default run.
[ ! -e "$leaked" ] && ok "pre-set PIBAR_CTL did not leak into default runs" \
    || bad "default runs wrote into the inherited PIBAR_CTL ($leaked)"

# 3. $PIBAR_CTL set: links land there instead.
ctl_dir=$scratch/ctl
run_setup "PIBAR_CTL=$ctl_dir"
rc=$?
[ "$rc" -eq 0 ] && ok "setup.sh with PIBAR_CTL exits 0 (rc=$rc)" \
    || bad "setup.sh with PIBAR_CTL exited $rc:
$(sed 's/^/      /' "$scratch/out")"
check_links "$ctl_dir"

# 4. The real repo sources were never chmodded (or otherwise touched).
[ "$(repo_modes)" = "$modes_before" ] && ok "repo source modes unchanged" \
    || bad "repo source modes changed: was:$modes_before now:$(repo_modes)"

echo
[ "$fails" -eq 0 ] && echo "setup-links: all checks passed" || echo "setup-links: $fails FAILED"
exit "$fails"

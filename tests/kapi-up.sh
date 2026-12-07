#!/bin/sh
# tests/kapi-up.sh — the argv kapi-up assembles: the context seam's precedence
# (CLI > tune.local > environment > none), pinned through a fake kapitsa that
# records argv and exits. The fake starts no engine and listens on no socket,
# so kapi-up's ready-wait reports its exit ("kapitsa serve exited 0") and the
# verb exits 1 — the assertion is the recorded argv, not the exit code.

set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(dirname -- "$here")
scratch=$(mktemp -d "${TMPDIR:-/tmp}/kapi-up.XXXXXX")

cleanup() { rm -rf "$scratch"; }
trap cleanup EXIT

# The script's own directory is its repo (tune.local and models.list sit beside
# it), so the copy under test lives here, with the fake engine beside it.
mkdir -p "$scratch/bin"
cp "$repo/kapi-up" "$scratch/bin/kapi-up"
cat > "$scratch/bin/kapitsa" <<'FAKE'
#!/bin/sh
echo "$@" > "$KAPI_ARGS"
exit 0
FAKE
chmod +x "$scratch/bin/kapitsa"

fail=0

# write_tune <content | __NONE__> — the standing file beside the script.
write_tune() {
    if [ "$1" = "__NONE__" ]; then
        rm -f "$scratch/bin/tune.local"
    else
        printf '%s\n' "$1" > "$scratch/bin/tune.local"
    fi
}

# run_kapiup [extra env assignments...] — the recorded argv lands in $scratch/args.
# env -u KAPI_CONTEXT first: the suite is hermetic whatever the outer shell exports
# (R1-F1 — an exported KAPI_CONTEXT made the bare-start case fail spuriously);
# a later NAME=value assignment in the same env call still wins over the -u.
run_kapiup() {
    rm -f "$scratch/args"
    (cd "$scratch/bin" \
        && env -u KAPI_CONTEXT HOME="$scratch" KAPITSA_HOME="$scratch/kapitsa" \
               PATH="$scratch/bin:$PATH" KAPI_ARGS="$scratch/args" "$@" \
               python3 kapi-up) >"$scratch/out" 2>&1
}

# tune.local's KAPI_CONTEXT is the box's standing value.
write_tune "KAPI_CONTEXT=420k"
run_kapiup
grep -q -- "--context 420k" "$scratch/args" \
    && echo "ok: kapi-up passes tune.local's KAPI_CONTEXT" \
    || { echo "FAIL: tune context: $(cat "$scratch/args" 2>/dev/null) | $(cat "$scratch/out")" >&2; fail=1; }

# No file: the environment answers (a standing decision outranks one shell's,
# but an exported value is still a value).
write_tune "__NONE__"
run_kapiup KAPI_CONTEXT=128k
grep -q -- "--context 128k" "$scratch/args" \
    && echo "ok: with no tune file the environment's KAPI_CONTEXT answers" \
    || { echo "FAIL: env context: $(cat "$scratch/args" 2>/dev/null)" >&2; fail=1; }

# The file wins over an export (the splash-tel convention KAPI_PORT already set).
write_tune "KAPI_CONTEXT=420k"
run_kapiup KAPI_CONTEXT=128k
grep -q -- "--context 420k" "$scratch/args" \
    && echo "ok: tune.local wins over an export" \
    || { echo "FAIL: file-over-env: $(cat "$scratch/args" 2>/dev/null)" >&2; fail=1; }

# The command line wins over both — and exactly once (no duplicated flag).
write_tune "KAPI_CONTEXT=420k"
# (the CLI case needs the flag on kapi-up itself, not on env)
(cd "$scratch/bin" \
    && env -u KAPI_CONTEXT HOME="$scratch" KAPITSA_HOME="$scratch/kapitsa" \
           PATH="$scratch/bin:$PATH" KAPI_ARGS="$scratch/args" \
           python3 kapi-up --context 128k) >"$scratch/out" 2>&1
grep -q -- "--context 128k" "$scratch/args" && ! grep -q -- "420k" "$scratch/args" \
    && echo "ok: --context on the command line wins, once" \
    || { echo "FAIL: cli wins: $(cat "$scratch/args" 2>/dev/null)" >&2; fail=1; }

# Nothing standing, nothing exported: no --context at all (the engine's own
# default — the model's limit where memory holds it — stays the engine's call).
write_tune "__NONE__"
run_kapiup
if grep -q -- "--context" "$scratch/args" 2>/dev/null; then
    echo "FAIL: bare start invented a --context: $(cat "$scratch/args")" >&2; fail=1
else
    echo "ok: a bare start leaves the context to the engine"
fi

# R1-F1's pin: an exported KAPI_CONTEXT must not leak into ANY case — the suite
# passes with the variable exported in the outer shell (the reviewer demonstrated
# the old test failing spuriously this way). KAPI_SUITE_PINNED terminates the
# re-entry: the inner run skips the pin, so the recursion is one level deep.
if [ -z "${KAPI_SUITE_PINNED:-}" ]; then
    if KAPI_SUITE_PINNED=1 KAPI_CONTEXT=999k sh "$0" >/dev/null 2>&1; then
        echo "ok: the suite is hermetic against an exported KAPI_CONTEXT"
    else
        echo "FAIL: an exported KAPI_CONTEXT broke the suite" >&2; fail=1
    fi
fi

[ "$fail" = 0 ] && echo "PASS: kapi-up" || exit 1

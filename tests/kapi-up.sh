#!/bin/sh
# tests/kapi-up.sh — the argv kapi-up assembles: the context seam's precedence
# (CLI > tune.local > environment > none) and the model menu (non-tty first
# entry, KAPI_MODEL override, tty menu through a real pty), pinned through a
# fake kapitsa that records argv and exits. The fake starts no engine and
# listens on no socket, so kapi-up's ready-wait reports its exit ("kapitsa
# serve exited 0") and the verb exits 1 — the assertion is the recorded argv,
# not the exit code.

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
# env -u first: the suite is hermetic whatever the outer shell exports — the
# standing seams (R1-F1 of the context round: an exported KAPI_CONTEXT made the
# bare-start case fail spuriously; R1-F1 of the menu round: an exported
# KAPI_MODEL made three menu cases fail; SU19 adds the contract's MODEL, which
# would answer over the box default in every bare case). A later NAME=value
# assignment in the same env call still wins over the -u.
run_kapiup() {
    rm -f "$scratch/args"
    (cd "$scratch/bin" \
        && env -u KAPI_CONTEXT -u KAPI_MODEL -u MODEL HOME="$scratch" \
               KAPITSA_HOME="$scratch/kapitsa" \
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
    && env -u KAPI_CONTEXT -u KAPI_MODEL -u MODEL HOME="$scratch" \
           KAPITSA_HOME="$scratch/kapitsa" \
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

# --- the model menu (splash-up's shape) ---------------------------------------
# A box's menu beside the script: non-tty starts the FIRST entry (the box
# default, deterministically), KAPI_MODEL overrides it, and on a real tty the
# numbered menu answers a choice. The measured failure that motivated this:
# a copied kapi-up read no menu at all and silently began pulling the stock 35b.
printf 'alpha | the first\nbeta | the second\n' > "$scratch/bin/models.list"
write_tune "__NONE__"
run_kapiup
grep -q -- "--model alpha" "$scratch/args" \
    && echo "ok: non-tty starts the first menu entry" \
    || { echo "FAIL: menu default: $(cat "$scratch/args" 2>/dev/null)" >&2; fail=1; }

run_kapiup KAPI_MODEL=gamma
grep -q -- "--model gamma" "$scratch/args" \
    && echo "ok: KAPI_MODEL overrides the menu default" \
    || { echo "FAIL: KAPI_MODEL: $(cat "$scratch/args" 2>/dev/null)" >&2; fail=1; }

# SU19: the contract's MODEL answers over the box default — the declaration is
# not the menu's first entry, so the pin discriminates (the bare case above
# starts `alpha`; a dropped MODEL would record alpha, not super-vl).
run_kapiup MODEL=super-vl
grep -q -- "--model super-vl" "$scratch/args" \
    && ! grep -q -- "--model alpha" "$scratch/args" \
    && echo "ok: MODEL (the contract's env) answers over the box default" \
    || { echo "FAIL: MODEL: $(cat "$scratch/args" 2>/dev/null)" >&2; fail=1; }

# Both env names set: the contract's declaration wins over kapi-up's own.
run_kapiup MODEL=super-vl KAPI_MODEL=gamma
grep -q -- "--model super-vl" "$scratch/args" \
    && ! grep -q -- "gamma" "$scratch/args" \
    && echo "ok: MODEL answers over KAPI_MODEL when both are set" \
    || { echo "FAIL: MODEL vs KAPI_MODEL: $(cat "$scratch/args" 2>/dev/null)" >&2; fail=1; }

# The command line still wins over the declaration — the flag is a hand on the
# wheel the contract does not have.
rm -f "$scratch/args"
(cd "$scratch/bin" \
    && env -u KAPI_CONTEXT -u KAPI_MODEL HOME="$scratch" \
           KAPITSA_HOME="$scratch/kapitsa" \
           PATH="$scratch/bin:$PATH" KAPI_ARGS="$scratch/args" MODEL=super-vl \
           python3 kapi-up --model cli-wins) >"$scratch/out" 2>&1
grep -q -- "--model cli-wins" "$scratch/args" \
    && ! grep -q -- "super-vl" "$scratch/args" \
    && echo "ok: --model on the command line wins over MODEL" \
    || { echo "FAIL: cli vs MODEL: $(cat "$scratch/args" 2>/dev/null)" >&2; fail=1; }

# The tty path needs a real tty: a pty driver allocates one, feeds the choice,
# and lets the fake kapitsa record what kapi-up passes. kapi-up's output (menu
# included) lands in $scratch/tty.out.
run_tty() {  # run_tty <text-to-feed>
    rm -f "$scratch/args" "$scratch/tty.out"
    KAPI_TEST_SCRATCH="$scratch" python3 - "$1" <<'PY'
import os, pty, select, subprocess, sys, time
feed = sys.argv[1]
scratch = os.environ["KAPI_TEST_SCRATCH"]
base = dict(os.environ)
# The tty path is hermetic too: both standing seams stripped from the inherited
# environment (menu round R1-F1 — an exported KAPI_MODEL made three cases fail).
base.pop("KAPI_CONTEXT", None)
base.pop("KAPI_MODEL", None)
base.pop("MODEL", None)
env = dict(base,
           HOME=scratch, KAPITSA_HOME=scratch + "/kapitsa",
           PATH=scratch + "/bin:" + base["PATH"],
           KAPI_ARGS=scratch + "/args")
master, slave = pty.openpty()
p = subprocess.Popen([scratch + "/bin/kapi-up"], stdin=slave, stdout=slave,
                     stderr=slave, env=env, cwd=scratch + "/bin")
# The driver keeps the slave side open until AFTER the drain: closing it lets
# the pty tear down when the child exits, and macOS discards the buffered
# output with it — a SystemExit reason written a millisecond before exit would
# be lost to the assertion (measured: the message never reached tty.out).
def read_until_quiet(timeout_per_read=0.5, overall=10.0):
    """Read what the pty carries; quiet for timeout_per_read means done. select
    guards every read: with the driver holding the slave open, an empty master
    BLOCKS instead of erroring, so a bare os.read would hang the suite."""
    chunks = b""
    deadline = time.time() + overall
    while time.time() < deadline:
        ready, _, _ = select.select([master], [], [], timeout_per_read)
        if not ready:
            break
        try:
            chunk = os.read(master, 4096)
        except OSError:
            break
        if not chunk:
            break
        chunks += chunk
    return chunks

buf = read_until_quiet(0.5, 10.0)
while b"choice" not in buf:
    more = read_until_quiet(0.5, 1.0)
    if not more:
        break
    buf += more
os.write(master, feed.encode())
try:
    p.wait(timeout=10)
except subprocess.TimeoutExpired:
    p.kill()
    p.wait()
buf += read_until_quiet(0.5, 2.0)
os.close(slave)
os.close(master)
with open(scratch + "/tty.out", "wb") as f:
    f.write(buf)
PY
}

run_tty "2
"
grep -q -- "--model beta" "$scratch/args" \
    && echo "ok: the tty menu's choice 2 starts the second entry" \
    || { echo "FAIL: tty menu: $(cat "$scratch/args" 2>/dev/null) | $(cat "$scratch/tty.out" 2>/dev/null | tr -d '\r')" >&2; fail=1; }

run_tty "9
"
grep -q "no such choice" "$scratch/tty.out" 2>/dev/null \
    && [ ! -f "$scratch/args" ] \
    && echo "ok: an out-of-range choice dies with the reason, starts nothing" \
    || { echo "FAIL: bad choice: $(cat "$scratch/tty.out" 2>/dev/null | tr -d '\r')" >&2; fail=1; }
rm -f "$scratch/bin/models.list"

# --- KA1: the two mid-shutdown catch sites -------------------------------------
# A socket whose server dies between header and body raises IncompleteRead —
# an HTTPException, not an OSError. Site 1: live_instance()'s probe; site 2:
# the ready-wait loop's own poll. Both must skip and answer, never traceback.

# Site 1 — the run-dir socket dies on its FIRST poll (live_instance's own).
runA="$scratch/ka1a"
mkdir -p "$runA/bin" "$runA/kapitsa/run"
cp "$repo/kapi-up" "$runA/bin/kapi-up"
cp "$scratch/bin/kapitsa" "$runA/bin/kapitsa"
python3 "$here/fake_midbody_death.py" --socket "$runA/kapitsa/run/default.sock" \
    --die-on-poll 1 2>/dev/null &
mb_a=$!
for _ in $(seq 1 50); do
    [ -S "$runA/kapitsa/run/default.sock" ] && break
    sleep 0.1
done
(cd "$runA/bin" && env -u KAPI_CONTEXT -u KAPI_MODEL -u MODEL HOME="$runA" \
    KAPITSA_HOME="$runA/kapitsa" PATH="$runA/bin:$PATH" \
    KAPI_ARGS="$runA/args" python3 kapi-up) >"$runA/out" 2>&1
kill $mb_a 2>/dev/null
if grep -q "Traceback" "$runA/out"; then
    echo "FAIL: KA1 site 1: live_instance tracebacks on a mid-body death" >&2; fail=1
elif [ -f "$runA/args" ]; then
    echo "ok: KA1 site 1: live_instance skips a mid-body death and starts"
else
    echo "FAIL: KA1 site 1: no start recorded: $(cat "$runA/out")" >&2; fail=1
fi

# Site 2 — the ready-wait loop. live_instance SKIPS the socket (protocol 0),
# the fake kapitsa lingers a second, and the loop's own poll meets the death.
runB="$scratch/ka1b"
mkdir -p "$runB/bin" "$runB/kapitsa/run"
cp "$repo/kapi-up" "$runB/bin/kapi-up"
printf '#!/bin/sh\nsleep 1\necho "$@" > "$KAPI_ARGS"\n' > "$runB/bin/kapitsa"
chmod +x "$runB/bin/kapitsa"
python3 "$here/fake_midbody_death.py" --socket "$runB/kapitsa/run/default.sock" \
    --status-protocol 0 --die-on-poll 2 2>/dev/null &
mb_b=$!
for _ in $(seq 1 50); do
    [ -S "$runB/kapitsa/run/default.sock" ] && break
    sleep 0.1
done
(cd "$runB/bin" && env -u KAPI_CONTEXT -u KAPI_MODEL -u MODEL HOME="$runB" \
    KAPITSA_HOME="$runB/kapitsa" PATH="$runB/bin:$PATH" \
    KAPI_ARGS="$runB/args" python3 kapi-up) >"$runB/out" 2>&1
kill $mb_b 2>/dev/null
if grep -q "Traceback" "$runB/out"; then
    echo "FAIL: KA1 site 2: the ready-wait loop tracebacks on a mid-body death" >&2; fail=1
elif [ -f "$runB/args" ]; then
    echo "ok: KA1 site 2: the ready-wait loop survives and reports the exit"
else
    echo "FAIL: KA1 site 2: no start recorded: $(cat "$runB/out")" >&2; fail=1
fi

# R1-F1's pin: an exported KAPI_CONTEXT must not leak into ANY case — the suite
# passes with the variable exported in the outer shell (the reviewer demonstrated
# the old test failing spuriously this way). SU19 extends the exported trio to
# MODEL. KAPI_SUITE_PINNED terminates the re-entry: the inner run skips the pin,
# so the recursion is one level deep.
if [ -z "${KAPI_SUITE_PINNED:-}" ]; then
    if KAPI_SUITE_PINNED=1 KAPI_CONTEXT=999k KAPI_MODEL=delta MODEL=epsilon sh "$0" >/dev/null 2>&1; then
        echo "ok: the suite is hermetic against exported KAPI_CONTEXT and KAPI_MODEL"
    else
        echo "FAIL: exported KAPI_CONTEXT/KAPI_MODEL/MODEL broke the suite" >&2; fail=1
    fi
fi

[ "$fail" = 0 ] && echo "PASS: kapi-up" || exit 1

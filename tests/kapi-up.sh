#!/bin/sh
# tests/kapi-up.sh — the argv kapi-up assembles: the context seam's precedence
# (CLI > the menu's ctx column > tune.local > environment > none) and
# the model menu (non-tty first entry, KAPI_MODEL override, tty menu through a
# real pty), pinned through a fake kapitsa that records argv and exits. That
# fake starts no engine and listens on no socket, so kapi-up's ready-wait
# reports its exit ("kapitsa serve exited 0") and the verb exits 1 — the
# assertion is the recorded argv, not the exit code. The row-write section
# is the exception: it runs the suite's socket-serving fake (fake_kapitsa.py)
# so the ready path completes and the models.json write is asserted.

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
env > "${KAPI_ENV:-/dev/null}"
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

# run_kapiup [extra env assignments...] — the recorded argv lands in $scratch/args,
# the engine environment in $scratch/env. env -u first: the suite is hermetic
# whatever the outer shell exports — the standing seams (an exported KAPI_CONTEXT
# made the bare-start case fail spuriously; an exported KAPI_MODEL made three
# menu cases fail; the contract's MODEL would answer over the box default in
# every bare case), plus the engine-knob seams below. A later NAME=value
# assignment in the same env call still wins over the -u.
run_kapiup() {
    rm -f "$scratch/args" "$scratch/env"
    (cd "$scratch/bin" \
        && env -u KAPI_CONTEXT -u KAPI_MODEL -u MODEL \
               -u KAPI_DISK_CACHE -u KAPI_PREFILL_CHUNK -u KAPI_IDLE_UNLOAD -u KAPI_TIMING \
               -u NI_HISTORY_WAIT_MS -u NI_ANE -u NI_EMPTY_T HOME="$scratch" \
               KAPITSA_HOME="$scratch/kapitsa" \
               PATH="$scratch/bin:$PATH" KAPI_ARGS="$scratch/args" KAPI_ENV="$scratch/env" "$@" \
               python3 kapi-up) >"$scratch/out" 2>&1
}

# tune.local's KAPI_CONTEXT is the box's standing value.
write_tune "KAPI_CONTEXT=420k"
run_kapiup
grep -q -- "--context 420k" "$scratch/args" \
    && echo "ok: kapi-up passes tune.local's KAPI_CONTEXT" \
    || { echo "FAIL: tune context: $(cat "$scratch/args" 2>/dev/null) | $(cat "$scratch/out")" >&2; fail=1; }

# No file: the environment answers.
write_tune "__NONE__"
run_kapiup KAPI_CONTEXT=128k
grep -q -- "--context 128k" "$scratch/args" \
    && echo "ok: with no tune file the environment's KAPI_CONTEXT answers" \
    || { echo "FAIL: env context: $(cat "$scratch/args" 2>/dev/null)" >&2; fail=1; }

# An export wins over the file: the env knob is this run's strongest ask.
write_tune "KAPI_CONTEXT=420k"
run_kapiup KAPI_CONTEXT=128k
grep -q -- "--context 128k" "$scratch/args" \
    && echo "ok: an export wins over tune.local" \
    || { echo "FAIL: env-over-file: $(cat "$scratch/args" 2>/dev/null)" >&2; fail=1; }

# The command line wins over the file — and exactly once (no duplicated flag).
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

# The environment beats even the typed flag (dykzei's ladder: the env knob
# sits above the engine flag).
write_tune "__NONE__"
(cd "$scratch/bin" \
    && env -u KAPI_MODEL -u MODEL HOME="$scratch" \
           KAPITSA_HOME="$scratch/kapitsa" KAPI_CONTEXT=256k \
           PATH="$scratch/bin:$PATH" KAPI_ARGS="$scratch/args" \
           python3 kapi-up --context 128k) >"$scratch/out" 2>&1
grep -q -- "--context 256k" "$scratch/args" && ! grep -q -- "128k" "$scratch/args" \
    && echo "ok: KAPI_CONTEXT wins over --context" \
    || { echo "FAIL: env vs cli: $(cat "$scratch/args" 2>/dev/null)" >&2; fail=1; }

# Nothing standing, nothing exported: no --context at all (the engine's own
# default — the model's limit where memory holds it — stays the engine's call).
write_tune "__NONE__"
run_kapiup
if grep -q -- "--context" "$scratch/args" 2>/dev/null; then
    echo "FAIL: bare start invented a --context: $(cat "$scratch/args")" >&2; fail=1
else
    echo "ok: a bare start leaves the context to the engine"
fi

# --- the model menu -------------------------------------------------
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

# The contract's MODEL answers over the box default — the declaration is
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

# The environment beats even the typed flag (dykzei's ladder): the exported
# declaration is the strongest ask, the flag answers beneath it.
rm -f "$scratch/args"
(cd "$scratch/bin" \
    && env -u KAPI_CONTEXT -u KAPI_MODEL HOME="$scratch" \
           KAPITSA_HOME="$scratch/kapitsa" \
           PATH="$scratch/bin:$PATH" KAPI_ARGS="$scratch/args" MODEL=super-vl \
           python3 kapi-up --model cli-wins) >"$scratch/out" 2>&1
grep -q -- "--model super-vl" "$scratch/args" \
    && ! grep -q -- "cli-wins" "$scratch/args" \
    && echo "ok: MODEL wins over --model (env is the strongest ask)" \
    || { echo "FAIL: env vs --model: $(cat "$scratch/args" 2>/dev/null)" >&2; fail=1; }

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
# environment (an exported KAPI_MODEL made three cases fail).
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

# --- the ctx column ---------------------------------------------------------------
# The menu's third column is the box's context table: it answers for the model
# that answers the table, under the environment and --context, over the file
# fallback (tune.local). The recording fake above dies, so the assertion
# is the recorded argv again.
printf 'alpha | the first | 420k\nbeta | the second\n' > "$scratch/bin/models.list"

# The table answers when nothing hand-set does.
write_tune "__NONE__"
run_kapiup
grep -q -- "--context 420k" "$scratch/args" \
    && echo "ok: the menu's ctx column answers a bare start" \
    || { echo "FAIL: table: $(cat "$scratch/args" 2>/dev/null) | $(cat "$scratch/out")" >&2; fail=1; }

# --context still wins over the table, once.
(cd "$scratch/bin" \
    && env -u KAPI_CONTEXT -u KAPI_MODEL -u MODEL HOME="$scratch" \
           KAPITSA_HOME="$scratch/kapitsa" \
           PATH="$scratch/bin:$PATH" KAPI_ARGS="$scratch/args" \
           python3 kapi-up --context 128k) >"$scratch/out" 2>&1
grep -q -- "--context 128k" "$scratch/args" && ! grep -q -- "420k" "$scratch/args" \
    && echo "ok: --context wins over the table" \
    || { echo "FAIL: cli vs table: $(cat "$scratch/args" 2>/dev/null)" >&2; fail=1; }

# The environment outranks the table too.
run_kapiup KAPI_CONTEXT=128k
grep -q -- "--context 128k" "$scratch/args" && ! grep -q -- "420k" "$scratch/args" \
    && echo "ok: KAPI_CONTEXT wins over the ctx column" \
    || { echo "FAIL: env vs table: $(cat "$scratch/args" 2>/dev/null)" >&2; fail=1; }

# The table wins over the file fallback.
write_tune "KAPI_CONTEXT=999k"
run_kapiup
grep -q -- "--context 420k" "$scratch/args" \
    && echo "ok: the ctx column wins over tune.local's KAPI_CONTEXT" \
    || { echo "FAIL: table vs tune: $(cat "$scratch/args" 2>/dev/null)" >&2; fail=1; }

# An entry without ctx — or a model the table does not name — falls through
# to the box fallback.
run_kapiup KAPI_MODEL=beta
grep -q -- "--context 999k" "$scratch/args" \
    && echo "ok: a ctx-less entry falls through to the box fallback" \
    || { echo "FAIL: ctx-less: $(cat "$scratch/args" 2>/dev/null)" >&2; fail=1; }
run_kapiup MODEL=org/repo
grep -q -- "--context 999k" "$scratch/args" \
    && echo "ok: a pasted repo id falls through to the box fallback" \
    || { echo "FAIL: repo id: $(cat "$scratch/args" 2>/dev/null)" >&2; fail=1; }

# The served-id spelling: the cold-start contract declares the id kapitsa
# serves the model by (nemotron-3.5-super-vl), not the table's alias — the
# table answers when the alias is the served id's trailing name, so the box's
# deliberate window rides the contract instead of the engine's default. An
# alias not trailing names nothing and still falls through.
run_kapiup MODEL=vendor-13b-alpha
grep -q -- "--context 420k" "$scratch/args" \
    && echo "ok: the table answers the served-id spelling (alias trailing)" \
    || { echo "FAIL: served-id: $(cat "$scratch/args" 2>/dev/null) | $(cat "$scratch/out")" >&2; fail=1; }
run_kapiup MODEL=vendor-alpha-13b
grep -q -- "--context 999k" "$scratch/args" \
    && echo "ok: an alias not trailing falls through to the box fallback" \
    || { echo "FAIL: not-trailing: $(cat "$scratch/args" 2>/dev/null)" >&2; fail=1; }
write_tune "__NONE__"
rm -f "$scratch/bin/models.list"

# --- the engine knobs ---------------------------------------------------------
# The TTFT seams: engine flags on the env > flag > tune.local ladder, and
# tune.local's NI_* lines riding to the engine as environment (an exported
# NI_* wins over the file — the env ladder). The recording fake dumps its
# environment to $KAPI_ENV beside argv.

# The typed flags ride through.
write_tune "__NONE__"
(cd "$scratch/bin" \
    && env -u KAPI_CONTEXT -u KAPI_MODEL -u MODEL \
           -u KAPI_DISK_CACHE -u KAPI_PREFILL_CHUNK -u KAPI_IDLE_UNLOAD -u KAPI_TIMING \
           -u NI_HISTORY_WAIT_MS -u NI_ANE HOME="$scratch" \
           KAPITSA_HOME="$scratch/kapitsa" \
           PATH="$scratch/bin:$PATH" KAPI_ARGS="$scratch/args" KAPI_ENV="$scratch/env" \
           python3 kapi-up --disk-cache 16G --prefill-chunk 4096 --idle-unload 0 --timing prefill) >"$scratch/out" 2>&1
grep -q -- "--disk-cache 16G" "$scratch/args" && grep -q -- "--prefill-chunk 4096" "$scratch/args" \
    && grep -q -- "--idle-unload 0" "$scratch/args" && grep -q -- "--timing prefill" "$scratch/args" \
    && echo "ok: the engine knobs ride the command line" \
    || { echo "FAIL: knob flags: $(cat "$scratch/args" 2>/dev/null) | $(cat "$scratch/out")" >&2; fail=1; }

# tune.local stands in for them.
write_tune "KAPI_DISK_CACHE=8G
KAPI_PREFILL_CHUNK=2048
KAPI_IDLE_UNLOAD=auto
KAPI_TIMING=ttft"
run_kapiup
grep -q -- "--disk-cache 8G" "$scratch/args" && grep -q -- "--prefill-chunk 2048" "$scratch/args" \
    && grep -q -- "--idle-unload auto" "$scratch/args" && grep -q -- "--timing ttft" "$scratch/args" \
    && echo "ok: tune.local's KAPI_* knobs stand in for the flags" \
    || { echo "FAIL: tune knobs: $(cat "$scratch/args" 2>/dev/null) | $(cat "$scratch/out")" >&2; fail=1; }

# The environment beats flag and file — and a KAPI_* line never becomes an
# environment var: it is kapi-up's knob, translated to a flag.
write_tune "KAPI_DISK_CACHE=8G"
(cd "$scratch/bin" \
    && env -u KAPI_CONTEXT -u KAPI_MODEL -u MODEL \
           -u KAPI_PREFILL_CHUNK -u KAPI_IDLE_UNLOAD -u KAPI_TIMING \
           -u NI_HISTORY_WAIT_MS -u NI_ANE HOME="$scratch" \
           KAPITSA_HOME="$scratch/kapitsa" \
           PATH="$scratch/bin:$PATH" KAPI_ARGS="$scratch/args" KAPI_ENV="$scratch/env" \
           KAPI_DISK_CACHE=4G python3 kapi-up --disk-cache 2G) >"$scratch/out" 2>&1
grep -q -- "--disk-cache 4G" "$scratch/args" && ! grep -q -E -- "--disk-cache (8G|2G)" "$scratch/args" \
    && ! grep -q "^KAPI_DISK_CACHE=8G$" "$scratch/env" \
    && echo "ok: KAPI_DISK_CACHE env wins over flag and file; a tune KAPI_* line never becomes an env var" \
    || { echo "FAIL: env vs file vs flag: $(cat "$scratch/args" 2>/dev/null) | $(grep KAPI "$scratch/env" 2>/dev/null)" >&2; fail=1; }

# tune.local's NI_* lines ride to the engine's environment.
write_tune "NI_HISTORY_WAIT_MS=9000
NI_ANE=0"
run_kapiup
grep -q "^NI_HISTORY_WAIT_MS=9000$" "$scratch/env" && grep -q "^NI_ANE=0$" "$scratch/env" \
    && echo "ok: tune.local's NI_* lines reach the engine environment" \
    || { echo "FAIL: NI tune: $(grep NI_ "$scratch/env" 2>/dev/null) | $(cat "$scratch/out")" >&2; fail=1; }

# An exported NI_* wins over the file — the env ladder.
write_tune "NI_HISTORY_WAIT_MS=9000"
run_kapiup NI_HISTORY_WAIT_MS=100
grep -q "^NI_HISTORY_WAIT_MS=100$" "$scratch/env" && ! grep -q "^NI_HISTORY_WAIT_MS=9000$" "$scratch/env" \
    && echo "ok: an exported NI_* wins over tune.local" \
    || { echo "FAIL: NI env-over-file: $(grep NI_HISTORY "$scratch/env" 2>/dev/null)" >&2; fail=1; }

# An empty-valued NI_* line is no answer — it does not ride, as on the KAPI_*
# ladder (an empty export/flag/file value leaves the knob unanswered).
write_tune "NI_EMPTY_T="
run_kapiup
if grep -q "^NI_EMPTY_T=" "$scratch/env"; then
    echo "FAIL: an empty-valued NI_* line rode to the engine env" >&2; fail=1
else
    echo "ok: an empty-valued NI_* line does not ride to the engine"
fi

# A tune.local line that is neither NI_* nor a kapi-up knob never becomes an
# environment var.
write_tune "SOMETHING_ELSE=1"
run_kapiup
if grep -q "^SOMETHING_ELSE=1$" "$scratch/env"; then
    echo "FAIL: a non-NI tune line leaked into the engine env" >&2; fail=1
else
    echo "ok: a non-NI tune.local line does not ride to the engine"
fi
write_tune "__NONE__"

# --- the row-write -----------------------------------------------------------------
# The ctx column is what kapi-up PASSES; the row-write is what it LANDS: the
# served window (/status's context_length) into the served id's row in pi's
# models.json. This needs a fake that serves a REAL control socket — the
# suite's own fake_kapitsa.py — so the ready path completes. HOME is a
# scratch, so the writer's $HOME/.pi/agent/models.json is hermetic too.
runC="$scratch/rowwrite"
mkdir -p "$runC/bin" "$runC/kapitsa/run" "$runC/.pi/agent"
cp "$repo/kapi-up" "$runC/bin/kapi-up"
cat > "$runC/bin/kapitsa" <<'FAKE'
#!/bin/sh
echo "$@" > "$KAPI_ARGS"
exec python3 "$FAKE_KAPITSA" --socket "$FAKE_SOCKET" --model "$FAKE_MODEL_ID"
FAKE
chmod +x "$runC/bin/kapitsa"
cat > "$runC/.pi/agent/models.json" <<'JSON'
{
  "providers": {
    "Kapitsa": {
      "baseUrl": "http://localhost:8013/v1",
      "api": "openai-completions",
      "apiKey": "fake",
      "models": [
        { "id": "other-model", "contextWindow": 1 },
        { "id": "fake-served", "reasoning": true, "input": ["text"] }
      ]
    }
  }
}
JSON

# launch_row <served-id> — one kapi-up against the socket fake. The launched
# fake serves forever and holds the pidfile's pid, so the runner kills it and
# waits it out before returning: a stale socket would read as a live instance
# and refuse the next start.
launch_row() {
    rm -f "$runC/args" "$runC/out"
    (cd "$runC/bin" \
        && env -u KAPI_CONTEXT -u KAPI_MODEL -u MODEL HOME="$runC" \
               KAPITSA_HOME="$runC/kapitsa" \
               PATH="$runC/bin:$PATH" KAPI_ARGS="$runC/args" \
               FAKE_KAPITSA="$here/fake_kapitsa.py" \
               FAKE_SOCKET="$runC/kapitsa/run/fake.sock" \
               FAKE_MODEL_ID="$1" \
               python3 kapi-up --port 8013) >"$runC/out" 2>&1
    rc=$?
    pidfile="$runC/Library/Logs/kapi-tel/serve-8013.pid"
    if [ -f "$pidfile" ]; then
        kill "$(cat "$pidfile")" 2>/dev/null
        for _ in $(seq 1 50); do
            kill -0 "$(cat "$pidfile")" 2>/dev/null || break
            sleep 0.1
        done
    fi
    rm -f "$runC/kapitsa/run/fake.sock"
    return $rc
}

# row_ctx <id> — the served row's contextWindow, or nothing.
row_ctx() {
    python3 - "$runC/.pi/agent/models.json" "$1" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1]))
rows = {m["id"]: m for m in cfg["providers"]["Kapitsa"]["models"]}
print(rows.get(sys.argv[2], {}).get("contextWindow"))
PY
}

# The served window lands in the row that names the served id (the fake
# reports 262144); the other row is untouched; the launch exits 0.
launch_row fake-served
rc=$?
if [ "$rc" != 0 ]; then
    echo "FAIL: row-write: kapi-up exited $rc: $(cat "$runC/out")" >&2; fail=1
elif [ "$(row_ctx fake-served)" != 262144 ]; then
    echo "FAIL: row-write: served row contextWindow = $(row_ctx fake-served)" >&2; fail=1
elif [ "$(row_ctx other-model)" != 1 ]; then
    echo "FAIL: row-write: the agreeing row changed" >&2; fail=1
else
    echo "ok: the served window lands in the row that names the served id"
fi

# A second up on an agreeing row: the note says untouched, the file stands.
cp "$runC/.pi/agent/models.json" "$runC/after-first"
launch_row fake-served
rc=$?
if [ "$rc" = 0 ] && grep -q "untouched" "$runC/out" \
    && cmp -s "$runC/after-first" "$runC/.pi/agent/models.json"; then
    echo "ok: a second up leaves an agreeing row untouched"
else
    echo "FAIL: row-write idempotent (rc $rc): $(cat "$runC/out")" >&2; fail=1
fi

# A served id no row names: a note, never a new row — the file is untouched.
launch_row fake-unknown
rc=$?
if [ "$rc" = 0 ] && grep -q "no row for 'fake-unknown'" "$runC/out" \
    && cmp -s "$runC/after-first" "$runC/.pi/agent/models.json"; then
    echo "ok: a rowless served id is a note; the file is untouched"
else
    echo "FAIL: row-write rowless (rc $rc): $(cat "$runC/out")" >&2; fail=1
fi

# --- the two mid-shutdown catch sites ----------------------------------------------
# A socket whose server dies between header and body raises IncompleteRead —
# an HTTPException, not an OSError. Site 1: live_instance()'s probe; site 2:
# the ready-wait loop's own poll. Both must skip and answer, never traceback.

# Site 1 — the run-dir socket dies on its FIRST poll (live_instance's own).
runA="$scratch/site1"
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
    echo "FAIL: mid-body site 1: live_instance tracebacks on a mid-body death" >&2; fail=1
elif [ -f "$runA/args" ]; then
    echo "ok: mid-body site 1: live_instance skips a mid-body death and starts"
else
    echo "FAIL: mid-body site 1: no start recorded: $(cat "$runA/out")" >&2; fail=1
fi

# Site 2 — the ready-wait loop. live_instance SKIPS the socket (protocol 0),
# the fake kapitsa lingers a second, and the loop's own poll meets the death.
runB="$scratch/site2"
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
    echo "FAIL: mid-body site 2: the ready-wait loop tracebacks on a mid-body death" >&2; fail=1
elif [ -f "$runB/args" ]; then
    echo "ok: mid-body site 2: the ready-wait loop survives and reports the exit"
else
    echo "FAIL: mid-body site 2: no start recorded: $(cat "$runB/out")" >&2; fail=1
fi

# The hermeticity pin: an exported seam must not leak into ANY case — the
# suite passes with the variables exported in the outer shell (the reviewer
# demonstrated the old test failing spuriously this way). The pin names every
# box seam the suite strips: the contract trio, the four engine knobs, and
# NI_HISTORY_WAIT_MS / NI_ANE. NI_EMPTY_T is a case-local fixture name —
# run_kapiup strips it (an external export would break its absence assertion),
# and the pin never exports it. Each pin value differs from every value the
# suite's cases write or assert — tune files, CLI flags, explicit env — so a
# dropped -u leaks a different value and the case fails; a collision masks it. KAPI_SUITE_PINNED
# terminates the re-entry: the inner run skips the pin, so the recursion is one
# level deep.
if [ -z "${KAPI_SUITE_PINNED:-}" ]; then
    if KAPI_SUITE_PINNED=1 KAPI_CONTEXT=777k KAPI_MODEL=delta MODEL=epsilon \
       KAPI_DISK_CACHE=32G KAPI_PREFILL_CHUNK=8192 KAPI_IDLE_UNLOAD=5 KAPI_TIMING=both \
       NI_HISTORY_WAIT_MS=9001 NI_ANE=1 sh "$0" >/dev/null 2>&1; then
        echo "ok: the suite is hermetic against exported KAPI_CONTEXT, KAPI_MODEL, MODEL, the knob and NI_* seams"
    else
        echo "FAIL: exported seams broke the suite" >&2; fail=1
    fi
fi

[ "$fail" = 0 ] && echo "PASS: kapi-up" || exit 1

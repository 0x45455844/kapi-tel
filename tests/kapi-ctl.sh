#!/bin/sh
# tests/kapi-ctl.sh — status / models / stop / up / restart against the fake
# control socket. up/restart run a FAKE sibling kapi-up (the real one would
# launch the engine): the sibling-behind-this-script rule is what they prove.

set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(dirname -- "$here")
scratch=$(mktemp -d "${TMPDIR:-/tmp}/kapi-ctl.XXXXXX")
sock="$scratch/default.sock"

cleanup() {
    [ -f "$scratch/pid" ] && kill -KILL "$(cat "$scratch/pid")" 2>/dev/null
    rm -rf "$scratch"
}
trap cleanup EXIT

python3 "$here/fake_kapitsa.py" --socket "$sock" &
echo $! > "$scratch/pid"
for _ in $(seq 1 50); do
    [ -S "$sock" ] && break
    sleep 0.1
done
[ -S "$sock" ] || { echo "FAIL: fake never listened" >&2; exit 1; }

fail=0

# status: pretty JSON with the identity fields.
out=$(KAPI_SOCKET="$sock" python3 "$repo/kapi-ctl" status) || {
    echo "FAIL: status exited nonzero" >&2; exit 1; }
printf '%s' "$out" | python3 -c "
import json,sys
d = json.load(sys.stdin)
assert d['protocol'] == 1, 'protocol'
assert d['state'] == 'ready', 'state'
assert d['model']['id'] == 'qwen3.6-35b-a3b', 'model'
assert d['engine']['memory']['budget_bytes'] == 40 * 2**30, 'memory'
" && echo "ok: status is valid protocol-1 JSON" || { echo "FAIL: status parse" >&2; fail=1; }

# models: the current model marked, the stale one named.
out=$(KAPI_SOCKET="$sock" python3 "$repo/kapi-ctl" models)
printf '%s' "$out" | grep -q "^\* qwen3.6-35b-a3b" \
    && echo "ok: models marks the current one" || { echo "FAIL: models current: $out" >&2; fail=1; }
printf '%s' "$out" | grep -q "stale" \
    && echo "ok: models flags the stale one" || { echo "FAIL: models stale: $out" >&2; fail=1; }
printf '%s' "$out" | grep -q "no_drafter" \
    && echo "ok: models shows the fit plan" || { echo "FAIL: models fits: $out" >&2; fail=1; }

# stop: 202, and the socket goes away with the process.
out=$(KAPI_SOCKET="$sock" python3 "$repo/kapi-ctl" stop) || {
    echo "FAIL: stop exited nonzero" >&2; exit 1; }
printf '%s' "$out" | grep -q "stop requested" \
    && echo "ok: stop reports 202" || { echo "FAIL: stop: $out" >&2; fail=1; }
sleep 0.3
[ -S "$sock" ] && { echo "FAIL: socket survived stop" >&2; fail=1; } \
    || echo "ok: socket removed after stop"

# logs: no log file -> a hint, not a traceback.
err=$(HOME="$scratch" python3 "$repo/kapi-ctl" logs 9999 2>&1) && fail=1
printf '%s' "$err" | grep -q "kapitsa logs" \
    && echo "ok: logs without a file hints at kapitsa logs" \
    || { echo "FAIL: logs hint: $err" >&2; fail=1; }

# --- up / restart: the sibling kapi-up rule ---------------------------------
# A copy of kapi-ctl in a scratch dir whose sibling kapi-up is a recorder:
# the pair-beside-the-script rule is the claim, so the fake must sit where
# the real install would — next to the script being run.
mkdir -p "$scratch/bin"
cp "$repo/kapi-ctl" "$scratch/bin/kapi-ctl"
cat > "$scratch/bin/kapi-up" <<'FAKE'
#!/bin/sh
echo "$@" > "$KAPI_UP_ARGS"
# SU19: the contract's MODEL rides the env to the started instance — record it
# on a second line so the pins can tell the declaration from the argv.
printf 'MODEL=%s\n' "${MODEL:-}" >> "$KAPI_UP_ARGS"
FAKE
chmod +x "$scratch/bin/kapi-up"

export KAPI_UP_ARGS="$scratch/up.args"
python3 "$scratch/bin/kapi-ctl" up --model 27b --port 8123 || fail=1
grep -q -- "--model 27b --port 8123" "$scratch/up.args" \
    && echo "ok: up forwards every argument to the sibling kapi-up" \
    || { echo "FAIL: up argv: $(cat "$scratch/up.args" 2>/dev/null)" >&2; fail=1; }

# restart with a live instance: stop it, then resume the SAME shape from the
# running /status config (35b on 8000, context 256k, 2 slots).
sock2="$scratch/restart.sock"
python3 "$here/fake_kapitsa.py" --socket "$sock2" &
echo $! > "$scratch/pid2"
for _ in $(seq 1 50); do
    [ -S "$sock2" ] && break
    sleep 0.1
done
[ -S "$sock2" ] || { echo "FAIL: fake never listened (restart)" >&2; fail=1; }

KAPI_SOCKET="$sock2" python3 "$scratch/bin/kapi-ctl" restart || fail=1
[ -S "$sock2" ] && { echo "FAIL: socket survived restart" >&2; fail=1; } \
    || echo "ok: restart stopped the live instance"
grep -q -- "--model 35b --port 8000 --context 256k --slots 2" "$scratch/up.args" \
    && echo "ok: restart resumes the running config" \
    || { echo "FAIL: restart argv: $(cat "$scratch/up.args" 2>/dev/null)" >&2; fail=1; }
kill -KILL "$(cat "$scratch/pid2")" 2>/dev/null
rm -f "$scratch/pid2"

# restart with NO live instance: it starts rather than refusing.
# KAPITSA_HOME is scoped to scratch on purpose (review R1-F1): find_socket()
# also globs the run dir, so a live socket in the box's real ~/.cache/kapitsa
# answers and restart resumes it instead of reporting "no live instance" —
# the check flaked 1/9 with Kapitsa resident.
rm -f "$scratch/up.args"
KAPI_SOCKET="$scratch/never.sock" KAPITSA_HOME="$scratch/kapitsa-home" \
    python3 "$scratch/bin/kapi-ctl" restart 2>"$scratch/restart.err" || fail=1
grep -q "no live instance" "$scratch/restart.err" \
    && echo "ok: restart with nothing live just starts" \
    || { echo "FAIL: restart cold: $(cat "$scratch/restart.err")" >&2; fail=1; }

# restart survives the instance dying MID-RESPONSE (R1-F1): the wait loop's
# /status poll raises IncompleteRead — an HTTPException, NOT an OSError — and
# kapi-up must still run with the resumed config. The plain fake_kapitsa.py
# cannot produce this deterministically (a clean exit removes the socket before
# the poll ever sees a short body), so this section brings its own rigged fake.
sock3="$scratch/midbody.sock"
python3 "$here/fake_midbody_death.py" --socket "$sock3" --model midbody-model --port 8013 &
echo $! > "$scratch/pid3"
for _ in $(seq 1 50); do
    [ -S "$sock3" ] && break
    sleep 0.1
done
[ -S "$sock3" ] || { echo "FAIL: midbody fake never listened" >&2; fail=1; }

KAPI_SOCKET="$sock3" python3 "$scratch/bin/kapi-ctl" restart 2>"$scratch/midbody.err" || fail=1
grep -q -- "--model midbody-model --port 8013" "$scratch/up.args" \
    && echo "ok: restart survives the mid-response death and resumes the config" \
    || { echo "FAIL: midbody: $(cat "$scratch/midbody.err") | argv: $(cat "$scratch/up.args" 2>/dev/null)" >&2; fail=1; }
kill -KILL "$(cat "$scratch/pid3")" 2>/dev/null
rm -f "$scratch/pid3"

# --- the port door: the R9 shape pibar's cold-start contract speaks ----------
# pibar's exit rule calls `kapi-ctl stop <port>` — the port as the argument,
# the shape every twin ships (pibar's stop_cold_ed). This door used to refuse
# the argument (SU12's residual: the exit rule logged "ED stop failed" and the
# box held both engines), so the contract's stop half was dead on arrival.
# Pinned both ways: the box's tuned port proceeds, a foreign port is refused
# naming both — and the tuned port is read through the code's OWN reader, so
# no second rule about tune.local exists here.
start_fake() {
    python3 "$here/fake_kapitsa.py" --socket "$sock" &
    echo $! > "$scratch/pid"
    for _ in $(seq 1 50); do
        [ -S "$sock" ] && break
        sleep 0.1
    done
    [ -S "$sock" ] || { echo "FAIL: fake never listened" >&2; exit 1; }
}
tuned=$(python3 -c "
import importlib.util, importlib.machinery
loader = importlib.machinery.SourceFileLoader('kapi_ctl', '$repo/kapi-ctl')
spec = importlib.util.spec_from_loader('kapi_ctl', loader)
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
print(m.tune_port())
")
wrong=$((tuned + 1))

err=$(KAPI_SOCKET="$sock" python3 "$repo/kapi-ctl" status "$wrong" 2>&1) && fail=1
printf '%s' "$err" | grep -q "not :$wrong" \
    && echo "ok: status refuses a foreign port, naming both" \
    || { echo "FAIL: status foreign port: $err" >&2; fail=1; }

err=$(KAPI_SOCKET="$sock" python3 "$repo/kapi-ctl" stop "$wrong" 2>&1) && fail=1
printf '%s' "$err" | grep -q "not :$wrong" \
    && echo "ok: stop refuses a foreign port, naming both" \
    || { echo "FAIL: stop foreign port: $err" >&2; fail=1; }

# The plain stop above consumed the first fake; the tuned-port pins need it back.
start_fake
out=$(KAPI_SOCKET="$sock" python3 "$repo/kapi-ctl" status "$tuned") || {
    echo "FAIL: status with the tuned port exited nonzero" >&2; exit 1; }
printf '%s' "$out" | python3 -c "import json,sys; json.load(sys.stdin)" \
    && echo "ok: status with the tuned port proceeds" \
    || { echo "FAIL: status tuned: $out" >&2; fail=1; }

# pibar's exact call: stop with the tuned port proceeds — 202, socket removed.
out=$(KAPI_SOCKET="$sock" python3 "$repo/kapi-ctl" stop "$tuned") || {
    echo "FAIL: stop with the tuned port exited nonzero" >&2; exit 1; }
printf '%s' "$out" | grep -q "stop requested" \
    && echo "ok: stop with the tuned port proceeds (pibar's call)" \
    || { echo "FAIL: stop tuned: $out" >&2; fail=1; }
sleep 0.3
[ -S "$sock" ] && { echo "FAIL: socket survived tuned stop" >&2; fail=1; } \
    || echo "ok: socket removed after tuned stop"

# The exit rule's second stop: the happy path already stopped the instance, and
# the family ctl's stop on a free port is a no-op — pibar's exit rule assumes it,
# and a rc=1 here read as "ED stop failed — the box may hold both engines" over a
# box holding ONE (seen live on leg r-2026-12-09-143626).
out=$(KAPI_SOCKET="$sock" python3 "$repo/kapi-ctl" stop "$tuned") || {
    echo "FAIL: stop on a free port exited nonzero" >&2; exit 1; }
printf '%s' "$out" | grep -q "nothing to stop" \
    && echo "ok: stop on a free port is a no-op (the exit rule's second stop)" \
    || { echo "FAIL: free-port stop: $out" >&2; fail=1; }

# --- SU19: up/restart answer the cold-start contract's own shape -------------
# `env MODEL='<model>' kapi-ctl up <port>`: the declared port used to fall into
# the forwarded tail and be dropped by kapi-up's parse_known_args (SU12's
# residual — a misconfigured box started the tuned port under the declaration's
# name and failed at the READY wait). Pinned both doors: the declared port
# rides as --port with MODEL riding the env, and a foreign port is refused
# naming both — the stop door's semantics — starting nothing. The scratch
# copy's tune.local is THIS section's fixture: the tuned port is 8013 by the
# test's own writing, so no second rule about the box's tune file lives here.
printf 'KAPI_PORT=8013\n' > "$scratch/bin/tune.local"

rm -f "$scratch/up.args"
MODEL=super-vl python3 "$scratch/bin/kapi-ctl" up 8013 || fail=1
grep -q -- "--port 8013" "$scratch/up.args" \
    && grep -q "^MODEL=super-vl" "$scratch/up.args" \
    && echo "ok: up forwards the declared port and rides MODEL (pibar's call)" \
    || { echo "FAIL: up contract: $(cat "$scratch/up.args" 2>/dev/null)" >&2; fail=1; }

# R1-F1's ordering pin: the declared port rides BEFORE the forwarded tail, so
# an explicit --port in the tail wins by kapi-up's later-occurrence rule — the
# same order restart builds, in both verbs.
rm -f "$scratch/up.args"
python3 "$scratch/bin/kapi-ctl" up 8013 --port 9999 || fail=1
grep -q -- "--port 8013 --port 9999" "$scratch/up.args" \
    && echo "ok: up orders the declared port before the tail (the flag wins)" \
    || { echo "FAIL: up ordering: $(cat "$scratch/up.args" 2>/dev/null)" >&2; fail=1; }

rm -f "$scratch/up.args"
err=$(MODEL=super-vl python3 "$scratch/bin/kapi-ctl" up 8014 2>&1) && fail=1
printf '%s' "$err" | grep -q ":8013" \
    && printf '%s' "$err" | grep -q ":8014" \
    && [ ! -f "$scratch/up.args" ] \
    && echo "ok: up refuses a foreign port, naming both, starting nothing" \
    || { echo "FAIL: up foreign: $err" >&2; fail=1; }

# restart honors the declaration over the resumed shape: the fake's live config
# is 35b on :8000 with context 256k and 2 slots; the contract declares super-vl
# on :8013 — the started shape carries neither the resumed model nor the resumed
# port, and the resumed config still fills context and slots.
sock4="$scratch/su19.sock"
python3 "$here/fake_kapitsa.py" --socket "$sock4" &
echo $! > "$scratch/pid4"
for _ in $(seq 1 50); do
    [ -S "$sock4" ] && break
    sleep 0.1
done
[ -S "$sock4" ] || { echo "FAIL: fake never listened (SU19 restart)" >&2; exit 1; }

rm -f "$scratch/up.args"
KAPI_SOCKET="$sock4" MODEL=super-vl python3 "$scratch/bin/kapi-ctl" restart 8013 || fail=1
grep -q -- "--port 8013" "$scratch/up.args" \
    && ! grep -q -- "--model" "$scratch/up.args" \
    && ! grep -q -- "--port 8000" "$scratch/up.args" \
    && grep -q -- "--context 256k --slots 2" "$scratch/up.args" \
    && grep -q "^MODEL=super-vl" "$scratch/up.args" \
    && echo "ok: restart honors the declared port and model over the resumed shape" \
    || { echo "FAIL: restart contract: $(cat "$scratch/up.args" 2>/dev/null)" >&2; fail=1; }

# R1-F6's pin: the cold path carries the declared port too — the same argv the
# warm path builds, so the door's equality is not load-bearing for a cold start.
rm -f "$scratch/up.args"
KAPI_SOCKET="$scratch/never.sock" KAPITSA_HOME="$scratch/kapitsa-home" \
    python3 "$scratch/bin/kapi-ctl" restart 8013 2>"$scratch/cold.err" || fail=1
grep -q "no live instance" "$scratch/cold.err" \
    && grep -q -- "--port 8013" "$scratch/up.args" \
    && echo "ok: a cold restart carries the declared port" \
    || { echo "FAIL: cold restart: $(cat "$scratch/cold.err") | $(cat "$scratch/up.args" 2>/dev/null)" >&2; fail=1; }
[ -S "$sock4" ] && { echo "FAIL: socket survived restart" >&2; fail=1; } \
    || echo "ok: the declared-port restart stopped the live instance"
kill -KILL "$(cat "$scratch/pid4")" 2>/dev/null
rm -f "$scratch/pid4"

# The same door on restart: a foreign port is refused naming both, and the live
# instance is NOT stopped under a foreign port's name.
python3 "$here/fake_kapitsa.py" --socket "$sock4" &
echo $! > "$scratch/pid4"
for _ in $(seq 1 50); do
    [ -S "$sock4" ] && break
    sleep 0.1
done
[ -S "$sock4" ] || { echo "FAIL: fake never listened (SU19 restart door)" >&2; exit 1; }

err=$(KAPI_SOCKET="$sock4" python3 "$scratch/bin/kapi-ctl" restart 8014 2>&1) && fail=1
printf '%s' "$err" | grep -q ":8013" \
    && printf '%s' "$err" | grep -q ":8014" \
    && [ -S "$sock4" ] \
    && echo "ok: restart refuses a foreign port, naming both, leaving the live one" \
    || { echo "FAIL: restart foreign: $err" >&2; fail=1; }
kill -KILL "$(cat "$scratch/pid4")" 2>/dev/null
rm -f "$scratch/pid4"

[ "$fail" = 0 ] && echo "PASS: kapi-ctl" || exit 1

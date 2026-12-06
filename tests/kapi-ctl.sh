#!/bin/sh
# tests/kapi-ctl.sh — status / models / stop against the fake control socket.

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

[ "$fail" = 0 ] && echo "PASS: kapi-ctl" || exit 1

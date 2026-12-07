#!/bin/sh
# tests/kapi-tel-once.sh — kapi-tel --once renders the fields that matter.
#
# The fixture is a FAKE Kapitsa on a REAL Unix socket (protocol 1), because
# the transport IS part of the shape under test: HTTP over AF_UNIX, the
# /status JSON, the discovery via $KAPI_SOCKET. Nothing touches a real
# Kapitsa or the real $KAPITSA_HOME.

set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(dirname -- "$here")
scratch=$(mktemp -d "${TMPDIR:-/tmp}/kapi-tel.XXXXXX")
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

out=$(KAPI_SOCKET="$sock" python3 "$repo/kapi-tel" --once) || {
    echo "FAIL: kapi-tel --once exited nonzero" >&2; exit 1; }

fail=0
check() {
    if printf '%s' "$out" | grep -q "$1"; then
        echo "ok: $2"
    else
        echo "FAIL: missing '$1' ($2)" >&2; fail=1
    fi
}

check "kapi · ready"                "header: state"
check "qwen3.6-35b-a3b"             "header: model id"
check "allocated"                   "memory: allocated"
check "budget"                      "memory: budget"
check "0b 1042 tok"                 "slots: busy slot with tokens"
check "1i 0 tok"                    "slots: idle slot"
check "ram 1 ent"                   "cache: ram entries"
check "ssd 2 ent"                   "cache: ssd entries"
check "tok/cycle"                   "drafts: tokens per cycle"
check "since load"                  "drafts: first-sample window"
check "req-1 openai writing"        "requests: active request"
check "42.0 tok/s"                  "requests: tok/s"
check "model 35b"                   "config line"

# The first-tick crash guard, pinned at the function: a freshly loaded model
# reports drafts with ZERO counters, and the first frame divided by zero —
# kapi-tel crashed before drawing anything (ZeroDivisionError, reproduced on
# the pre-fix tree; the guard answers 0.00).
python3 - "$repo/kapi-tel" <<'PY' || fail=1
import importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader("kapi_tel", sys.argv[1])
spec = importlib.util.spec_from_loader("kapi_tel", loader)
m = importlib.util.module_from_spec(spec)
loader.exec_module(m)
out = m.drafts_line({"drafts": {"cycles": 0, "tokens": 0}}, {})
assert out.startswith("0.00 tok/cycle"), out
print("ok: drafts_line answers 0.00 on zero counters, no crash")
PY

# --json prints the raw status, verbatim.
json=$(KAPI_SOCKET="$sock" python3 "$repo/kapi-tel" --json)
printf '%s' "$json" | python3 -c "import json,sys; d=json.load(sys.stdin); sys.exit(0 if d.get('protocol')==1 else 1)" \
    && echo "ok: --json is valid protocol-1 status" || { echo "FAIL: --json" >&2; fail=1; }

# No socket anywhere: a clear refusal, not a traceback.
err=$(KAPI_SOCKET="$scratch/none.sock" KAPITSA_HOME="$scratch/empty" \
      python3 "$repo/kapi-tel" --once 2>&1) && fail=1
printf '%s' "$err" | grep -q "no live Kapitsa instance" \
    && echo "ok: dead socket refused cleanly" || { echo "FAIL: dead socket: $err" >&2; fail=1; }

# POST /stop takes the fake down; kapi-tel then refuses too.
KAPI_SOCKET="$sock" python3 "$repo/kapi-ctl" stop >/dev/null 2>&1
sleep 0.3
KAPI_SOCKET="$sock" python3 "$repo/kapi-tel" --once >/dev/null 2>&1 && fail=1
echo "ok: after stop, kapi-tel refuses"

[ "$fail" = 0 ] && echo "PASS: kapi-tel-once" || exit 1

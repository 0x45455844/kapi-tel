#!/bin/sh
# tests/tel-adapter.sh — the adapter gate: kapi-tel speaks the schema.
#
# The adapter (tel_schema.to_common, engine="kapitsa") turns a socket /status
# dict into the 14 common fields through the SAME map the copied schema's
# validator pins — value-for-value against fixtures/kapi_status_busy.json (the
# kapi-tel fake's documented busy shape) — and render() carries the native
# dashboard AND the common block. The ABSENT set is this row's hardest
# content: seven fields kapitsa's surface does not carry (TTFT, prefill rate,
# queue depth, four lifetime counters) pin as None, and the IDLE fixture (no
# engine block at all) pins the whole spine absent but the derived cache hits.
# Mutations, both ways: a broken mapped path, a changed fixture value, a render
# that lost its common block, and an ABSENT filled in by the map each fail the
# pins for the right reason. No engine, no socket: the fixtures are surfaces.

set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(dirname -- "$here")
scratch=$(mktemp -d "${TMPDIR:-/tmp}/tel-adapter.XXXXXX")
trap 'rm -rf "$scratch"' EXIT INT TERM

fails=0
ok() { echo "  ok   — $1"; }
bad() { echo "  FAIL — $1"; fails=$((fails + 1)); }

cat >"$scratch/check.py" <<'PY'
"""Pin the adapter + render against ROOT. Usage: check.py ROOT
Exit 0 when every pin holds, 1 with one line per broken pin."""
import importlib.machinery, importlib.util, json, sys
from pathlib import Path

sys.dont_write_bytecode = True  # the gate must not leave __pycache__/ in the repo
root = Path(sys.argv[1])

def load(name, filename):
    loader = importlib.machinery.SourceFileLoader(name, str(root / filename))
    spec = importlib.util.spec_from_loader(name, loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod

st = load("kapi_tel", "kapi-tel")   # imports tel_schema from ROOT's dir
ts = st.tel_schema
busy = json.loads((root / "fixtures" / "kapi_status_busy.json").read_text())
idle = json.loads((root / "fixtures" / "kapi_status_idle.json").read_text())

# The recorded fixture's values — literals on purpose: the pin is against
# the fixture, not against the adapter's own reading of it. The seven None
# pins ARE the ABSENT set: the mapping says what kapitsa's surface does not
# carry, and the pin says the adapter obeys it.
EXPECTED = {
    "decode_tok_s": 42.0,                 # derive: requests[].tokens_per_second (in-flight)
    "prefill_tok_s": None,                # ABSENT
    "ttft_ms": None,                      # ABSENT
    "cache_hits": 4,                      # derive: ram.hits 3 + ssd.hits 1
    "cache_reused_tokens": 900,           # engine.cache.ram.hit_tokens
    "memory_current_bytes": 32212254720,  # engine.memory.allocated_bytes
    "memory_limit_bytes": 42949672960,    # engine.memory.budget_bytes
    "queue_waiting": None,                # ABSENT
    "requests_submitted": None,           # ABSENT
    "requests_completed": None,           # ABSENT
    "requests_failed": None,              # ABSENT
    "decode_tokens_total": None,          # ABSENT
    "drafted_tokens": 260,                # engine.drafts.tokens
    "accepted_draft_tokens": 160,         # derive: tokens 260 - cycles 100
}

fails = 0
def check(name, cond):
    global fails
    if cond:
        print(f"  ok   — {name}")
    else:
        print(f"  FAIL — {name}")
        fails += 1

common = ts.to_common(busy, engine="kapitsa")
check("the adapter emits every spine field", sorted(common) == sorted(ts.FIELD_NAMES))
for field, expected in EXPECTED.items():
    check(f"{field} = {expected} on the busy fixture", common.get(field) == expected)

# The idle fixture: weights released, no engine block — the whole spine reads
# None except the derived cache hits, which answer 0 (no cache, no hits).
idle_common = ts.to_common(idle, engine="kapitsa")
absent_but_derived = [f for f in ts.FIELD_NAMES if f != "cache_hits"]
check("the idle dump (no engine block) reads None everywhere but cache_hits",
      all(idle_common.get(f) is None for f in absent_but_derived))
check("the idle dump's derived cache_hits is 0", idle_common.get("cache_hits") == 0)

out = st.render(busy, {}, {}, [])
check("render carries the native view", out.startswith("== kapi ·"))
check("render carries the common view", "== common schema" in out)
block = out.split("== common schema", 1)[1] if "== common schema" in out else ""
for field in ts.FIELD_NAMES:
    check(f"the block speaks {field} — schema drift shows up here", field in block)
for pinned in [
    "decode_tok_s 42.00 tok/s  prefill_tok_s ?  ttft_ms ?",
    "cache_hits 4  cache_reused_tokens 900 tok",
    "memory_current_bytes 30.00 G  memory_limit_bytes 40.00 G",
    "queue_waiting ?",
    "requests_submitted ?  requests_completed ?  requests_failed ?",
    "decode_tokens_total ? tok  drafted_tokens 260  accepted_draft_tokens 160",
]:
    check(f"the common block shows {pinned.split('  ')[0].split(' ')[0]} as pinned", pinned in out)

sys.exit(1 if fails else 0)
PY

echo "== the adapter + render pin against the recorded fixtures =="
python3 "$scratch/check.py" "$repo" && ok "all 14 fields, the ABSENT set, and the rendered block" \
    || bad "the pins broke on the unmutated repo"

mutate() {  # mutate NAME — copy the repo's pinned files into $scratch/NAME
    name=$1
    root="$scratch/$name"
    mkdir -p "$root/fixtures"
    cp "$repo/kapi-tel" "$repo/tel_schema.py" "$root/"
    cp "$repo/fixtures/kapi_status_busy.json" "$repo/fixtures/kapi_status_idle.json" "$root/fixtures/"
}

echo "== a broken mapped path turns the adapter pins red =="
mutate broken-path
python3 - "$scratch/broken-path/tel_schema.py" <<'PY'
import sys
p = sys.argv[1]
src = open(p).read()
assert '"drafted_tokens": {"path": "engine.drafts.tokens"}' in src
open(p, "w").write(src.replace(
    '"drafted_tokens": {"path": "engine.drafts.tokens"}',
    '"drafted_tokens": {"path": "engine.drafts.tokens_BOGUS"}'))
PY
python3 "$scratch/check.py" "$scratch/broken-path" 2>/dev/null \
    && bad "a bogus drafted_tokens path passed the pins" \
    || ok "drafted_tokens pointed at a bogus path: red"

echo "== a changed fixture value turns the value pins red =="
mutate changed-fixture
python3 - "$scratch/changed-fixture/fixtures/kapi_status_busy.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d["engine"]["drafts"]["tokens"] = 261   # the fixture moved; a literal pin must notice
json.dump(d, open(p, "w"))
PY
python3 "$scratch/check.py" "$scratch/changed-fixture" 2>/dev/null \
    && bad "drafts.tokens 260->261 in the fixture passed the literal pin" \
    || ok "drafts.tokens moved off the pinned literal: red"

echo "== a render that lost its common block turns the block pins red =="
mutate no-common-block
python3 - "$scratch/no-common-block/kapi-tel" <<'PY'
import sys
p = sys.argv[1]
src = open(p).read()
assert '"== common schema",' in src
open(p, "w").write(src.replace('"== common schema",', '"== common schmea",'))
PY
python3 "$scratch/check.py" "$scratch/no-common-block" 2>/dev/null \
    && bad "a render without its common block passed" \
    || ok "the common block renamed away: red"

echo "== an ABSENT filled in by the map turns the None pins red =="
mutate absent-filled
python3 - "$scratch/absent-filled/tel_schema.py" <<'PY'
import sys
p = sys.argv[1]
src = open(p).read()
old = ('"ttft_ms": {"absent": "no TTFT on the socket /status",\n'
       '                        "near": ["ttft", "first_token", "time_to_first"]}')
assert old in src, "the ttft_ms ABSENT spec moved — the mutation's anchor is stale"
open(p, "w").write(src.replace(old,
    '"ttft_ms": {"path": "engine.memory.kv_bytes"}'))
PY
python3 "$scratch/check.py" "$scratch/absent-filled" 2>/dev/null \
    && bad "an ABSENT filled in by the map passed the None pins" \
    || ok "ttft_ms given a path while kapitsa has no TTFT: red"

echo
[ $fails -eq 0 ] && echo "ALL PASS" || echo "FAILURES"
exit $fails
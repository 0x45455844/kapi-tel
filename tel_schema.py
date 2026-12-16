#!/usr/bin/env python3
"""tel_schema.py — the common telemetry schema and its validator.

The shared spine is MINIMAL by ruling: decode tok/s, prefill tok/s, TTFT, cache
hits/reuse, memory, queue, lifetime counts, drafts — nothing else. The mapping
names, per field, the source path on the engine's surface, a derivation, or
ABSENT with the reason. An engine's gap is an ABSENT entry here, never an
engine-side ask: kapitsa's socket /status has no TTFT, no prefill rate, no queue
depth and no lifetime counters (measured on the live dump in fixtures/).

Each engine repo carries its own independent copy of this schema and validates
its own surface; nothing here names or opens another engine's files.

Surface measured (fixtures/ records it):
  kapitsa control-socket GET /status, protocol 1 — a live idle dump
          (kapi_status_idle.json: weights released, no engine block) plus the
          loaded shape from tests/fake_kapitsa.py STATUS, documented
          from docs/control-socket.md and read against real engines.

Validator: every field of every engine resolves on the engine's primary fixture
to a number, or is declared ABSENT — and an ABSENT stays honest: the near-keys
named with it must appear NOWHERE in that engine's recorded fixtures, so an
engine that grows the metric fails here instead of quietly widening the gap.
Run: python3 tel_schema.py            (report + exit 0/1; gate: tests/tel-schema.sh)

to_common() is the adapter — it applies an engine's map to a LIVE surface
dict with the same specs the validator resolves, so the read path cannot drift
from the schema. kapi-tel renders native AND common through it.
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent

# The spine: (name, unit, meaning). A field joins only if at least one engine
# serves it, or its absence is itself a measured fact worth pinning.
FIELDS = [
    ("decode_tok_s", "tok/s", "decode throughput now — the in-flight request's rate (no aggregate on the socket)"),
    ("prefill_tok_s", "tok/s", "prefill throughput now"),
    ("ttft_ms", "ms", "time to first token, p50 of the window the engine keeps"),
    ("cache_hits", "count", "prefix-cache hits, lifetime"),
    ("cache_reused_tokens", "tokens", "prompt tokens served from cache instead of compute, lifetime"),
    ("memory_current_bytes", "bytes", "engine memory in use now"),
    ("memory_limit_bytes", "bytes", "the engine's memory ceiling (governor limit / Metal working set / budget)"),
    ("queue_waiting", "count", "requests waiting for a slot, now"),
    ("requests_submitted", "count", "requests accepted, lifetime"),
    ("requests_completed", "count", "requests finished, lifetime"),
    ("requests_failed", "count", "requests that died, lifetime"),
    ("decode_tokens_total", "tokens", "decode output tokens, lifetime"),
    ("drafted_tokens", "count", "draft tokens offered, lifetime"),
    ("accepted_draft_tokens", "count", "draft tokens accepted, lifetime"),
]

FIELD_NAMES = [f[0] for f in FIELDS]


# --- specs -------------------------------------------------------------------
# {"path": "a.b.c"}                direct path into the fixture JSON
# {"derive": fn, "src": "what"}    fn(fixture) -> value; src names it for the report
# {"absent": reason, "near": [k]}  not on the surface; k is scanned for (lowercased
#                                  substring of any key) so a grown engine fails here

def _sum_hits(fixture):
    cache = (fixture.get("engine") or {}).get("cache") or {}
    total = 0
    for tier in ("ram", "ssd"):
        hits = (cache.get(tier) or {}).get("hits")
        if isinstance(hits, (int, float)):
            total += hits
    return total


def _inflight_tok_s(fixture):
    """Kapitsa reports a rate only on the in-flight request rows; there is no
    aggregate. None when idle — the source is the rows, and the busy fixture
    pins them."""
    for request in fixture.get("requests") or []:
        rate = request.get("tokens_per_second")
        if isinstance(rate, (int, float)):
            return rate
    return None


def _accepted_drafts(fixture):
    """Kapitsa counts draft cycles and tokens; accepted = tokens - cycles
    (one accepted draft adds one token beyond its cycle — kapi-tel's own share
    formula, read the same way)."""
    drafts = (fixture.get("engine") or {}).get("drafts") or {}
    tokens, cycles = drafts.get("tokens"), drafts.get("cycles")
    if isinstance(tokens, (int, float)) and isinstance(cycles, (int, float)):
        return tokens - cycles
    return None


ENGINES = {
    "kapitsa": {
        "surface": "control-socket GET /status (protocol 1)",
        "primary": "fixtures/kapi_status_busy.json",
        "also": ["fixtures/kapi_status_idle.json"],
        "recorded": "idle: live dump (weights released, no engine block); "
                    "busy: the kapi-tel fake's STATUS (docs/control-socket.md shape)",
        "map": {
            "decode_tok_s": {"derive": _inflight_tok_s,
                             "src": "requests[].tokens_per_second (in-flight only; no aggregate)"},
            "prefill_tok_s": {"absent": "no prefill rate on the socket /status",
                              "near": ["prefill"]},
            "ttft_ms": {"absent": "no TTFT on the socket /status",
                        "near": ["ttft", "first_token", "time_to_first"]},
            "cache_hits": {"derive": _sum_hits, "src": "engine.cache.{ram,ssd}.hits"},
            "cache_reused_tokens": {"path": "engine.cache.ram.hit_tokens"},
            "memory_current_bytes": {"path": "engine.memory.allocated_bytes"},
            "memory_limit_bytes": {"path": "engine.memory.budget_bytes"},
            "queue_waiting": {"absent": "no queue depth; slots show concurrency, not a queue",
                              "near": ["queue", "queued", "waiting"]},
            "requests_submitted": {"absent": "no lifetime counters", "near": ["submitted"]},
            "requests_completed": {"absent": "no lifetime counters", "near": ["completed"]},
            "requests_failed": {"absent": "no lifetime counters", "near": ["failed"]},
            "decode_tokens_total": {"absent": "per-request completion_tokens only; no lifetime total",
                                    "near": ["decode_tokens", "output_tokens"]},
            "drafted_tokens": {"path": "engine.drafts.tokens"},
            "accepted_draft_tokens": {"derive": _accepted_drafts,
                                      "src": "engine.drafts.tokens - engine.drafts.cycles"},
        },
    },
}


# --- validation --------------------------------------------------------------

def _walk_keys(node, out):
    if isinstance(node, dict):
        for key, value in node.items():
            out.add(key.lower())
            _walk_keys(value, out)
    elif isinstance(node, list):
        for item in node:
            _walk_keys(item, out)
    return out


def _resolve(fixture, spec):
    """Returns (value, description) or raises LookupError."""
    if "path" in spec:
        node = fixture
        for part in spec["path"].split("."):
            if not isinstance(node, dict) or part not in node:
                raise LookupError(spec["path"])
            node = node[part]
        return node, spec["path"]
    if "derive" in spec:
        value = spec["derive"](fixture)
        if value is None:
            raise LookupError(spec["src"])
        return value, spec["src"]
    raise LookupError("malformed spec")


def check(engine: str, root: Path = HERE) -> list[str]:
    findings = []
    config = ENGINES[engine]
    fixtures = {}
    for rel in [config["primary"], *config["also"]]:
        path = root / rel
        if not path.exists():
            findings.append(f"{engine}: fixture missing: {rel}")
            return findings
        if rel.endswith(".txt"):
            continue  # companion surface, not parsed as JSON
        fixtures[rel] = json.loads(path.read_text())

    keys = set()
    for fixture in fixtures.values():
        _walk_keys(fixture, keys)

    for name in FIELD_NAMES:
        spec = config["map"].get(name)
        if spec is None:
            findings.append(f"{engine}.{name}: no mapping at all")
            continue
        if "absent" in spec:
            for near in spec["near"]:
                hit = next((k for k in keys if near in k), None)
                if hit:
                    findings.append(
                        f"{engine}.{name}: stale ABSENT — {engine} now shows key {hit!r}; "
                        f"move the field off ABSENT")
            continue
        try:
            _resolve(fixtures[config["primary"]], spec)
        except LookupError as error:
            findings.append(f"{engine}.{name}: does not resolve on {config['primary']} ({error})")
    return findings


def to_common(surface: dict, engine: str = "kapitsa") -> dict:
    """The adapter: an engine's live surface dict -> the common spine.

    Every field of the spine is a key; the value is the map's resolution on
    the surface, or None — "no value now": a key absent at this instant, a
    derivation without input (the in-flight rate when idle), or a field
    declared ABSENT. The reason an ABSENT is absent rides the map, not the
    output.
    """
    config = ENGINES[engine]
    common = {}
    for name in FIELD_NAMES:
        spec = config["map"].get(name)
        if spec is None or "absent" in spec:
            common[name] = None
            continue
        try:
            value, _description = _resolve(surface, spec)
        except LookupError:
            value = None
        common[name] = value
    return common


def main(argv: list[str]) -> int:
    engines = argv[1:] or list(ENGINES)
    bad = 0
    for engine in engines:
        config = ENGINES[engine]
        print(f"== {engine} — {config['surface']}")
        print(f"   recorded: {config['recorded']}")
        for name, unit, meaning in FIELDS:
            spec = config["map"].get(name, {})
            if "absent" in spec:
                source = f"ABSENT — {spec['absent']}"
            elif "path" in spec:
                source = spec["path"]
            else:
                source = spec.get("src", "?")
            print(f"   {name:<22} [{unit:<7}] {source}")
        findings = check(engine)
        for finding in findings:
            print(f"   FINDING: {finding}", file=sys.stderr)
        bad += len(findings)
        print(f"   -> {'OK' if not findings else f'{len(findings)} finding(s)'}")
    print("validator green" if not bad else f"validator RED ({bad} finding(s))")
    return 0 if not bad else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))

<!-- budget: ≤ 150 lines / 8 KB — read whole by whoever adopts or debugs a box:
     the whole outward interface of the scripts beside it. PROPOSED CAP —
     dykzei's to confirm or raise. At 126 / 6.9 KB → ok (cap still proposed).
     Check: ~/.pi/scripts/doc-budget -->

# kapi-tel

The Kapitsa toolchain for Apple silicon Macs: a local
[Kapitsa](https://github.com/nace-ai/kapitsa) server managed by
three small scripts — telemetry, control, launcher.

Runs on: **Apple silicon, macOS 14+**, with the `kapitsa` engine
(`brew install nace-ai/tap/kapitsa`). Kapitsa is Apple-silicon-only, so
this repo has no Linux/Windows path.

## Install

```sh
git clone git@github.com:0x45455844/kapi-tel.git
cd kapi-tel
./setup.sh
```

`setup.sh` SYMLINKS the scripts into `~/.local/bin` (the scripts resolve their
own directory for `tune.local` and `models.list` — a copy would orphan both
beside `~/.local/bin`, where neither lives), then the engine
(brew tap), checks PATH, and prints the next step. Idempotent — re-run
after a `git pull`. It does NOT download a model; the first `kapi-up` does.

## Daily use

```sh
kapi-up --model 35b        # engine up + verified; prints the endpoint lines
kapi-up                    # on a terminal: the menu from models.list
                           # (choice, [1] default, or paste an id); no tty:
                           # the first entry, else 35b. MODEL= overrides (the
                           # cold-start contract's env), then KAPI_MODEL
kapi-up --private          # 127.0.0.1 only (kapitsa's default binds 0.0.0.0)
kapi-up --port 8100 --context 128k --slots 2
KAPI_PORT=8300 kapi-up     # port from the environment (per-box default)
kapi-up                    # port from tune.local when set (see below)
kapi-up --foreground       # exec kapitsa serve in this terminal instead
kapi-ctl status            # the instance's /status (control socket)
kapi-ctl models            # downloaded models, fit plans, stale flags
kapi-ctl stop              # graceful: 202, exit 0, socket removed
kapi-ctl up [PORT] [args…]  # start via kapi-up — every argument forwarded.
                           # PORT is pibar's cold-start declaration: a foreign
                           # port is refused naming both; the declared port
                           # rides as --port. MODEL= in the env rides to the
                           # started instance (--model > MODEL > KAPI_MODEL)
kapi-ctl restart [PORT] [args…]  # stop, wait the socket out, kapi-up the SAME
                           # model/port/context/slots the running /status
                           # reported; nothing live → just starts. A declared
                           # PORT/MODEL answers over the resumed shape
kapi-ctl logs [PORT]       # tail the serve log of a kapi-up start
kapi-ctl key [PORT]        # the per-port API key (read-only; kapi-up generates)
kapi-tel                   # live dashboard: memory, slots, caches, drafts
kapi-tel --once            # single snapshot
kapi-tel --json            # raw /status
```

The server outlives the terminal that started it — manage it with
`kapi-ctl`, not the terminal. One engine at a time: `kapi-up` refuses
while a live instance holds its control socket.

## What talks to what

Kapitsa's control plane is a **Unix domain socket** per instance,
`$KAPITSA_HOME/run/<instance>.sock` (default `~/.cache/kapitsa`),
speaking protocol 1: HTTP/1.1 over AF_UNIX — `GET /status`, `GET /models`,
`GET /events` (SSE), `POST /stop`, `POST /model`. All three scripts read
that socket; `KAPI_SOCKET` or `--socket` names one instance, else the
first live `run/*.sock` answers. The inference port (default 8000) serves
the OpenAI/Anthropic/Ollama APIs — that is what pi points at, not these
scripts.

`kapi-tel` renders what `/status` carries: state, model, GPU memory
(budget/allocated/weights/kv), per-slot tokens, the ram + SSD prefix
caches with their hits, draft decoding (tokens per cycle and the drafted
share, from the change between two ticks), and active requests.

## Model menu (per box)

`models.list` (gitignored, beside the scripts) is this box's menu:
`alias | label [| ctx]` per line, first entry is the `kapi-up` default. Copy
`models.list.example` and edit — hardware differs per box. Aliases are
Kapitsa's catalog names (`35b`, `27b`, `bolt`, `super-vl`, `flash-next`,
…), not HF ids; `kapitsa doctor` prints what fits this Mac. The optional
`ctx` column is the box's context table: the window the model is
served at, in the engine's dialect (`420k`, `1m`, `max`). Precedence:
the exported `KAPI_CONTEXT` wins (the env knob is this run's strongest
ask — it beats even the typed flag), then `--context`, then the
answering entry's ctx, then tune.local's
`KAPI_CONTEXT` — nothing answering leaves it to the
engine. When an instance comes up ready, kapi-up writes the SERVED window
(`/status`'s `context_length`) into the served id's `contextWindow` in pi's
models.json — a served id no row names is a note, never a new row.

## Layout & state

| Path | What |
| --- | --- |
| `~/Library/Logs/kapi-tel/serve-<port>.log` | server output (kapi-up starts) |
| `~/Library/Logs/kapi-tel/serve-<port>.pid` | pid, written by `kapi-up` |
| `~/Library/Application Support/kapi-tel/api-keys/<port>` | per-port API key (generated once by `kapi-up`, `0600`; `kapi-ctl key` reads it) |
| `tune.local` *(a file, not a var)* | per-box standing decisions (gitignored): `NAME=value` lines; `KAPI_PORT` sets the default port, `KAPI_CONTEXT` the box fallback context (under the menu's ctx column), `KAPI_DISK_CACHE`/`KAPI_PREFILL_CHUNK`/`KAPI_IDLE_UNLOAD`/`KAPI_TIMING` engine knobs on the same ladder as `--context`, `NI_*` lines the engine's environment (kapitsa's tuning switches; an export wins). A non-empty export wins over the file — and over `--port`/`--context` too (env is the strongest ask); the file fills in what nothing asked; `mv tune.local tune.local.off` starts without it once |
| `~/.cache/kapitsa/run/*.sock` | instance control sockets (Kapitsa's own) |
| `models.list` | per-box menu (gitignored; format above) |

## Repo contents

- `setup.sh` — one-shot install / update (engine + scripts) for a fresh Mac
- `kapi-ctl` — instance control: status / models / stop / up / restart / logs / key
  (`up`/`stop`/`restart` are pibar's tier-1 verbs on one ctl — the family
  cold-start contract shells exactly these)
- `kapi-up` — the everyday launcher: background serve + ready-wait + endpoint lines
- `kapi-tel` — live /status dashboard (control socket, protocol 1)
- `tests/` — a fake Kapitsa on a real Unix socket, a rigged one that dies
  mid-response (the stop-wait loop's flake, pinned), + the suites `.gate` runs

## Not yet (the M5 box picks these up)

- pi `models.json` row wiring (kapi-up writes the served `contextWindow` into a row that already
  names the served id — but the row itself, its id and input, is
  still wired by hand)
- `kapi-webui` / `kapi-mirror` (web page + mirrors)
- the engine-view token (`run/<instance>.token`, for `GET /engine`)

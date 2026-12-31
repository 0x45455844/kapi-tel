#!/bin/sh
# setup.sh — install the kapi-tel scripts + the Kapitsa engine on an Apple
# silicon Mac: check the box, link the
# scripts into $PIBAR_CTL (default ~/.local/bin), install the engine, print
# the next step.
#
# It does NOT download a model — the first `kapi-up` does (tens of GB, better
# to eyeball it running).
#
# Idempotent: re-run after a `git pull` to update scripts and engine.

set -eu

die() { echo "setup.sh: $*" >&2; exit 1; }

# --- 0. Sanity ----------------------------------------------------------------
[ "$(uname -s)" = "Darwin" ] || die "this is for macOS"
[ "$(uname -m)" = "arm64" ] || die "expected arm64 (got $(uname -m))"
command -v python3 >/dev/null 2>&1 || die "python3 not found in PATH"

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
# The one key-command home: $PIBAR_CTL when the box sets it, ~/.local/bin
# otherwise — the same directory pibar resolves ctls from.
bin_dir="${PIBAR_CTL:-$HOME/.local/bin}"

# --- 1. Scripts ----------------------------------------------------------------
# A SYMLINK, not a copy: the scripts resolve their own
# directory for tune.local and models.list — a copy would orphan both beside
# ~/.local/bin, where neither lives, and the box would silently start the stock
# default on the stock port (measured: a copied kapi-up began pulling 35b on
# :8000 while the box's menu and tune file sat unread in the checkout).
mkdir -p "$bin_dir"
for script in kapi-tel kapi-ctl kapi-up; do
    [ -f "$here/$script" ] || die "missing $here/$script"
    chmod +x "$here/$script"
    # `ln -sfn` replaces a stale link (or a stray copy) instead of failing
    # on it, so a re-run is a plain update.
    ln -sfn "$here/$script" "$bin_dir/$script"
    echo "setup.sh: linked $bin_dir/$script -> $here/$script"
done

# --- 2. Engine -----------------------------------------------------------------
if command -v kapitsa >/dev/null 2>&1; then
    echo "setup.sh: kapitsa already installed: $(kapitsa --version 2>/dev/null || echo '?')"
elif command -v brew >/dev/null 2>&1; then
    echo "setup.sh: installing Kapitsa via brew (nace-ai/tap)…"
    brew install nace-ai/tap/kapitsa || die "brew install kapitsa failed"
else
    die "kapitsa not found and no Homebrew — install Kapitsa first:
  brew install nace-ai/tap/kapitsa"
fi

# --- 3. PATH and next steps ------------------------------------------------------
case ":$PATH:" in
    *":$bin_dir:"*) ;;
    *) echo "setup.sh: NOTE — $bin_dir is not on PATH; add:"
       echo "    export PATH=\"$bin_dir:\$PATH\"" ;;
esac

cat <<EOF

setup.sh: done. Next:
  kapi-up --model 35b        # first start downloads the model
  kapi-tel                   # live dashboard
  kapi-ctl status            # the instance's /status

Per-box model menu: copy models.list.example to models.list (gitignored)
and edit — hardware differs per box.
EOF

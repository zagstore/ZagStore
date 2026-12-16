#!/bin/bash
# Applies Zag patches to the pinned LiveContainer submodule (idempotent).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; LC="$HERE/../LiveContainer"
for p in "$HERE"/*.patch; do
    if git -C "$LC" apply --reverse --check "$p" 2>/dev/null; then echo "already applied: $(basename "$p")"
    else git -C "$LC" apply "$p" && echo "applied: $(basename "$p")"; fi
done

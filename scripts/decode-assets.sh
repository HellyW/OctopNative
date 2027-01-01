#!/bin/sh
# Decode base64 assets (pushed as text) back to binary before building.
# Generic: every *.b64 under App/ decodes to the same path minus the
# .b64 suffix (app icon, launch images, avatar videos, octopus avatar
# PNGs, and anything added later — no per-file lines to maintain).
set -eu
find App -name '*.b64' -type f | sort | while IFS= read -r src; do
    dst=${src%.b64}
    # GNU base64 (-d, stdout) vs macOS base64 (-D -i/-o).
    base64 -d "$src" > "$dst" 2>/dev/null || base64 -D -i "$src" -o "$dst"
done

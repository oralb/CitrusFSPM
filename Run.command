#!/bin/sh
set -eu
cd "$(dirname "$0")"
for julia in "${CITRUS_JULIA:-}" "$HOME"/.julia/juliaup/julia-1.12.7+*/Julia-*.app/Contents/Resources/julia/bin/julia "$HOME"/.juliaup/bin/julia /opt/homebrew/bin/julia /usr/local/bin/julia; do
    if [ -x "$julia" ]; then exec "$julia" --startup-file=no run.jl "$@"; fi
done
exec julia --startup-file=no run.jl "$@"

#!/bin/sh
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
runtime="$root/.runtime"
if [ "$(uname -s)-$(uname -m)" = "Darwin-arm64" ] && [ ! -x "$runtime/julia-1.12.7/bin/julia" ]; then
    cached="$HOME/Library/Caches/CitrusFSPM/0.1.0"
    if [ -x "$cached/julia-1.12.7/bin/julia" ]; then runtime=$cached; fi
fi
if [ "${1:-}" = render ]; then
    shift
    renderer="$root/tools/visualization"
    julia_render=${CITRUS_JULIA:-julia}
    if [ -z "${CITRUS_JULIA:-}" ] && [ -x "$runtime/julia-1.12.7/bin/julia" ]; then
        julia_render="$runtime/julia-1.12.7/bin/julia"
    fi
    export CITRUS_JULIA="$julia_render"
    render_env="$root/.runtime/render-python"
    if [ "${1:-}" = setup ]; then
        if [ -n "${CITRUS_RENDER_DEPOT:-}" ]; then export JULIA_DEPOT_PATH="$CITRUS_RENDER_DEPOT"; fi
        "$julia_render" --startup-file=no --project="$renderer/vpl" -e 'using Pkg; VERSION == v"1.12.7" || error("Julia 1.12.7 required"); Pkg.instantiate()'
        "${CITRUS_PYTHON312:-python3.12}" -m venv "$render_env"
        exec "$render_env/bin/python" -m pip install -r "$renderer/requirements.txt"
    fi
    python_render=${CITRUS_RENDER_PYTHON:-python3}
    if [ -z "${CITRUS_RENDER_PYTHON:-}" ] && [ -x "$render_env/bin/python" ]; then python_render="$render_env/bin/python"; fi
    exec "$python_render" "$renderer/render.py" "$@"
fi
cd "$root"
bundled="$runtime/julia-1.12.7/bin/julia"
if [ -z "${CITRUS_JULIA:-}" ] && [ "$(uname -s)-$(uname -m)" = "Darwin-arm64" ] && [ -x "$bundled" ]; then
    julia_bin=$bundled
    export JULIA_DEPOT_PATH="$runtime/depot" JULIA_LOAD_PATH="@:@stdlib" JULIA_PKG_OFFLINE=true JULIA_PKG_SERVER='http://127.0.0.1:9'
else
    julia_bin=${CITRUS_JULIA:-julia}
    if ! command -v "$julia_bin" >/dev/null 2>&1; then
        echo 'Install Julia 1.12.7 for your platform and set CITRUS_JULIA to its executable.' >&2
        exit 1
    fi
fi
threads=${CITRUS_THREADS:-1}
call_julia() { "$julia_bin" --startup-file=no --project="$root" --threads="$threads" "$@"; }
case "${1:-example}" in
    setup) call_julia -e 'using Pkg; VERSION == v"1.12.7" || error("Julia 1.12.7 required"); Pkg.instantiate(;update_registry=false)' ;;
    verify-release) call_julia tools/verify_release.jl ;;
    verify-inputs) call_julia tools/data/verify_inputs.jl ;;
    example) if [ "$#" -gt 0 ]; then shift; fi
        call_julia examples/namwon_48h.jl "${1:-runs/example}" ;;
    script) shift; call_julia "$@" ;;
    *) call_julia run.jl "$@" ;;
esac

#!/bin/sh
# Invoked only by the explicit download button. Keep packages out of system Python.
set -eu
umask 077
root=$1
uv=$2
worker=$3

child_pid=""
cleanup() {
    sig=$1
    code=$2
    trap - INT TERM HUP
    if [ -n "$child_pid" ]; then
        kill "-$sig" "$child_pid" 2>/dev/null || true
        wait "$child_pid" 2>/dev/null || true
    fi
    exit "$code"
}
trap 'cleanup TERM 143' TERM
trap 'cleanup INT 130' INT
trap 'cleanup HUP 129' HUP

run_step() {
    "$@" >&2 &
    child_pid=$!
    status=0
    wait "$child_pid" || status=$?
    child_pid=""
    return "$status"
}

mkdir -p "$root"
cd "$root"
rm -f ready

printf 'YAP_PROGRESS {"stage":"venv","detail":"Setting up private Python 3.12 runtime…"}\n'
run_step "$uv" --no-config venv --allow-existing --python 3.12 .venv

printf 'YAP_PROGRESS {"stage":"packages","detail":"Installing local MLX audio packages…"}\n'
run_step "$uv" --no-config pip install --python .venv/bin/python --only-binary=:all: \
    mlx==0.32.5 tokenizers==0.22.2 numpy==2.2.6 scipy==1.18.1 soundfile==0.13.1 pyloudnorm==0.2.0

exec .venv/bin/python -I -B "$worker" "$root" --install

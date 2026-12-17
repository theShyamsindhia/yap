#!/bin/sh
# Invoked only by the explicit download button. Keep packages out of system Python.
set -eu
umask 077
root=$1
uv=$2
worker=$3
mkdir -p "$root"
cd "$root"
rm -f ready
"$uv" --no-config venv --allow-existing --python 3.12 .venv
"$uv" --no-config pip install --python .venv/bin/python --only-binary=:all: \
    mlx==0.32.5 tokenizers==0.22.2 numpy==2.2.6 scipy==1.18.1 soundfile==0.13.1 pyloudnorm==0.2.0
exec .venv/bin/python -I -B "$worker" "$root" --install

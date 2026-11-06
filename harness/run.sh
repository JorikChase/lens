#!/bin/sh
# Offline check of the shader: renders GLASS and LIQUID over a synthetic desktop and times a frame.
# Outputs harness/out-glass.png, harness/out-liquid.png (ignored by git).
set -e
cd "$(dirname "$0")/.."
[ -f harness/backdrop.png ] || /usr/bin/python3 harness/make_backdrop.py
./build.sh
for m in glass liquid; do ./Lens --still harness/backdrop.png --out harness/out-$m.png --mode $m --bench 60; done

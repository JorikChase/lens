#!/bin/sh
# Builds ./Lens from Lens.mm. Shaders.metal is compiled at launch from the working directory
# (or $LENS_DIR), so shader edits need no rebuild: just relaunch.
set -e
cd "$(dirname "$0")"
clang++ -std=c++17 -O2 -fobjc-arc -Wall -Wno-unused-variable \
  -framework Cocoa -framework Metal -framework MetalKit -framework QuartzCore \
  -framework ScreenCaptureKit -framework CoreVideo -framework CoreMedia \
  -framework ImageIO -framework UniformTypeIdentifiers -framework Carbon \
  Lens.mm -o Lens
echo "built ./Lens"

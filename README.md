# Lens

Floating glass frames over the live screen: Metal + ScreenCaptureKit, one file of app code
(`Lens.mm`) and one shader (`Shaders.metal`). Not an `.app` yet, by choice: it runs from this folder.

```sh
./build.sh      # compiles ./Lens
./Lens          # run from Terminal; Terminal needs Screen Recording permission
```

`Shaders.metal` is compiled at launch, so shader edits need only a relaunch, no rebuild.
State (frames, paint, every look's settings) saves itself to
`~/Library/Application Support/Lens/state.json` and comes back on the next launch.

## Looks (M cycles)

| Look | Frames | Paint layer |
|---|---|---|
| GLASS | our shader, close to macOS 26 Liquid Glass: refraction through a curved slab, frost, lit rim, drop shadow, adaptive tint | same shader |
| LIQUID | the February look: strong warp along the slope, colour fringes, no frost or shadow | same shader |
| SYSTEM | Apple's own `NSGlassEffectView` in a merging container (no capture needed for the frames) | our shader |

Each look keeps its own settings. R resets the current look to its preset.

## Input (TAB switches EDIT and PASS)

- **EDIT**: drag on empty space draws a frame; drag a frame to move it, its edges or corners to resize;
  scroll on a frame changes its corner radius.
- **PASS**: clicks reach the desktop everywhere except on frames, which still move and resize.
- **PAINT** (P): drag paints glass height, right-drag or E erases; scroll = brush size,
  ⇧scroll = flow, 1/2/3 = flow presets. Esc leaves paint.
- **⌃⌥L** from any app brings Lens forward and flips EDIT and PASS.

| Key | Does |
|---|---|
| ↑ ↓ | choose a setting in the panel |
| ← → | change it (⌥ fine, ⇧ coarse) |
| curve widget | drag min, slope (middle), max of the height profile |
| ⌫ | delete the frame under the cursor |
| ⌘D | duplicate it |
| ⌘Z | undo (frames and strokes) |
| X | clear everything (undoable) |
| ⌘S | save now |
| H | hide the panel |
| ⌘Q | quit |

Old keys still work: ⌘± thickness, ⌘[ ] slope, ⇧± bevel.

## Settings

THICK slab height · BEVEL width of the curved edge · IOR · DISP spread of IOR across red to blue ·
FROST blur (mip level) · MAGNIFY pull toward the frame's centre · SAT · TINT lighten over dark,
darken over bright · RIM lit edge · SHADOW · MERGE how far apart frames still fuse · PAINT painted
height gain · WARP the non-physical slope push behind LIQUID.

## Offline render (the harness)

```sh
harness/run.sh
./Lens --still bg.png --out out.png [--mode glass|liquid] [--state state.json] [--set frost=2] [--bench 60]
```

Renders the shader over any image with the same renderer the live app uses, composited the way the
window server does. Without `--state` it draws a fixed demo scene. `--bench N` prints the GPU time of
a live frame. SYSTEM frames cannot render offline.

## State, 2026-11-06

Verified offline: both shader looks render as intended over the synthetic desktop; a frame costs
0.9 ms (GLASS) and 1.4 ms (LIQUID) median GPU time at 2880×1800, frost mips included. The app builds
and starts. **Not verified live:** the session that built this had no Screen Recording permission,
so the overlay itself, mouse pass-through, the hotkey and SYSTEM mode still need a run from Terminal.

Live, from iori's screenshots the same day: LIQUID paints the February look over real windows;
PASS lets clicks through (Ghostty took focus under the overlay); SYSTEM draws Apple's glass but the
Regular style came out as a dark frosted slab, so SYSTEM now defaults to the Clear style (FROST
under 0.5 = Clear, above = Regular; R resets a saved scene to the new default). The HUD title
showed "PASS ,Ä¬ clicks…": `%s` formatted the UTF-8 dash as Mac Roman, fixed. GLASS and the
hotkey are still unseen live.

What changed from the February MVP:
- Geometry in points, y down, for drawing and hit-testing alike. The MVP drew frames wider than
  their hit boxes by the screen's aspect ratio.
- Capture at full Retina resolution (the MVP captured at 1×), from the main display, excluding the
  whole process instead of one window id that did not exist yet at stream start.
- Paint height in a 16-bit float texture drawn incrementally; the MVP used 8 bits (banding in the
  normals) and redrew every stroke every frame, with per-stroke data over Metal's 4 KB inline limit.
- Pass-through follows mouse moves instead of a 20 Hz poll; moving keeps the grab point.
- Undo, delete, duplicate, autosave, a parameter panel, three looks, ⌘Q, a global hotkey.

Open: multi-display (main display only), an `.app` bundle when wanted, rotation of frames,
NSGlassEffectView's look over a transparent overlay window is untested.

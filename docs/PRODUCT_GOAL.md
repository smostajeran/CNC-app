# CNC-app product goal

**Target machine:** Domary / Bachin Draw **T-A4** (TA-4) — desktop XY pen plotter with stepper pen-lift Z.

**Problem:** Stock host software (“Panda” / Bachin Draw) is outdated and Windows-only.

**Product name:** **Penlift** (sole macOS host app). `Quill` and `TA4Host` were earlier names for the same app, not separate products.

**v1 — macOS host app (`Penlift`):** native SwiftUI app that replaces the essential Panda workflow over **USB serial GRBL 1.1**:

- Connect / disconnect, console (`$$`, `$I`)
- Status, soft-reset, unlock (`$X`), halt
- Jog X/Y, pen up/down (Z as mm height, not spindle RPM)
- Load G-code and stream with character-window flow control
- Import SVG paths (including curves) → pen G-code (workspace ~**390 × 200 mm**)
- 2D path preview and run progress

**Shared core:** `CNCCore` Swift package (serial, GRBL protocol, streamer, SVG→G-code, machine profile).

## v1.1 must-haves (forum / OEM pain)

Sourced from Bachin wiki tips, Apple Support Communities, and GRBL issues:

| Need | Status |
|------|--------|
| Native Mac host | Shipped |
| Axis invert + pen Z / feed settings UI | Shipped |
| Work origin set / go | Shipped |
| SVG curves + circle/ellipse | Shipped |
| Single-line text → G-code | Shipped |
| Multi-color SVG pen pause (`M0`) | Shipped |
| Foreign G-code normalize (`M3`/`M5`/`SM03` → Z) | Shipped |
| Inkscape template + file watch reload | Shipped |
| Drag/drop, paste job, Open With, recent files | Shipped |
| Faster GRBL streaming (127-byte window) | Shipped |
| Headless `scripts/send-gcode.py` | Shipped |

## Integrations

- **Inkscape:** export TA-4 workspace SVG; honor viewBox + translate/scale/matrix; watch open file for Save → reload; layer/stroke colors → pen-change pauses
- **macOS:** drag-drop, paste, document types, recent jobs, `penlift://` URL scheme (also accepts legacy `ta4host://`)
- **Other CAM/senders:** normalize servo pen G-code from Candle / Inkscape extensions
- **CLI:** `scripts/probe-grbl.py`, `scripts/send-gcode.py`

## v1.2 — Pressure-aware handwriting

| Need | Status |
|------|--------|
| Stylus / tablet pressure → motor Z | Shipped (ink canvas) |
| Trackpad speed → synthetic pressure | Shipped |
| SVG `stroke-width` → pressure → Z | Shipped |
| Light/hard Z calibration + sweep test | Shipped |
| `.ta4ink` save/load + SVG export | Shipped |

## v1.3 — Plotter setup

| Need | Status |
|------|--------|
| Step-by-step setup: power, direction, home, bed size, pen, in plain words | In review (not yet run on the plotter) |
| Ruler check: draw two 100 mm lines, measure, adjust `$100`/`$101` | In review (not yet run on the plotter) |
| Correct steps/mm so commanded mm ≈ measured mm (e.g. 10 mm = 10 mm) | Shipped |

## Stabilization & machine safety (in progress)

| Need | Status |
|------|--------|
| Exclusive serial `CommandCoordinator` (no jog/console during stream) | Shipped |
| Host-side M0 pen-change pause + Resume | Shipped |
| Modal G-code parser + job preflight before Start | Shipped |
| Ack-based progress; Idle before 100% complete | Shipped |
| Calibration requires probe; read-back + travel limits | Shipped |
| SVG Original size / Fit to bed / Custom; reject OOB (no silent clamp) | Shipped |
| Handwriting resample + pressure smoothing | Shipped |
| Setup / Create / Run modes + Frame Job + Diagnostics panel | Shipped |
| USB reconnect recovery, CI, notarization, DMG | Deferred |

## Page & Batch Composer (in progress)

| Need | Status |
|------|--------|
| True-size page formats on 390×200 bed (A4/A5/envelope/card/custom) | Shipped |
| SVG / text / handwriting elements with move/rotate/scale/duplicate | Shipped |
| Pen & Layer Studio (pressure, feed, delay, passes, colour) | Shipped |
| Path optimisation + draw/travel/ETA | Shipped |
| Frame Page + preflight from composed job | Shipped |
| CSV variable-data queue with pause / skip / preview | Shipped (MVP) |
| Reliable path-level resume, camera alignment, handwriting font studio | Deferred |

## Design studio

For people who cannot make an SVG: create the artwork in the app, on the Mac, iPad and iPhone.

| Need | Status |
|------|--------|
| Templates for cards, invitations, envelopes, labels and signs | Shipped |
| Text in single-stroke letterings (Hershey fonts) | Shipped — English letters, digits and punctuation only |
| One-pass handwriting, script and print letterings (EMS fonts, SIL OFL) | Shipped — English and accented Western European letters |
| Library of line-art graphics, frames and dividers | Shipped |
| Freehand drawing on the sheet | Shipped |
| Picture → pen lines (outline or single line) | Shipped — line art only, no photo shading |
| Move, resize, turn and re-order by hand, with undo | Shipped |
| Accented letters, Arabic and other scripts | Deferred |
| Camera capture, photo shading (hatching), filled shapes | Deferred |
| Plots from the studio verified on a plotter | Not done |

## Deferred

Handwriting font libraries / Bachin Write Android sync, Excel/tables, image raster shading, DXF, laser mode, Windows host, iOS (needs Wi‑Fi/BLE bridge), App Store polish, Inkscape extension that owns the serial port, camera registration, path-level resume after disconnect.

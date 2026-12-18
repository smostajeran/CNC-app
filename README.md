# Penlift (CNC-app)

Native **macOS**, **iPhone** and **iPad** host for the Bachin **T-A4** pen plotter — a modern replacement for the outdated Panda / Bachin Draw software.

**Penlift is the only app.** It was called `Quill` up to 1.3, and before that `TA4Host`; those folders/targets are retired. Use `Penlift/` / `Penlift.app` / scheme `Penlift`.

## Docs

- [Product goal](docs/PRODUCT_GOAL.md)
- [TA-4 hardware](docs/hardware/bachin-ta4.md)
- [Bachin 3C TA4 (Grbl_ESP32, swapped rails)](docs/hardware/bachin-3c-ta4.md)
- [GRBL probe log](docs/hardware/grbl-probe.md)
- [Pens and Generate](docs/pens-and-generate.md)
- [Projects: saving, opening and autosave](docs/projects.md)
- [Cutting with a knife](docs/knife-cutting.md)
- [Resuming a plot after the connection drops](docs/plot-resume.md)
- [Aligning the pen before a plot](docs/pen-alignment.md)
- [Using Penlift without a plotter: the simulated plotter](docs/simulator.md)
- [Write: words, a web page or a PDF in handwriting](docs/write.md)
- [Filling in a printed form](docs/form-filler.md)
- [Accounts: API contract](docs/account/api-v1.md), [backend handover](docs/account/handover.md) and [privacy drafts](docs/account/privacy.md)

## Project layout

| Path | Role |
|------|------|
| `CNCCore/` | Swift package — GRBL, serial, streaming, SVG→G-code, text, design templates and graphics, picture tracing, normalizer |
| `PenliftAIRelay/` | Swift package — the web service that lets a signed-in customer use Generate and Write's summary without an Anthropic key; see [the relay](docs/account/relay.md) |
| `Penlift/` | SwiftUI app sources, shared by the Mac and the iPhone/iPad targets (**main product**) |
| `PenliftMobile/` | iPhone and iPad only: app entry, top bar, lifecycle, icon, `Info.plist` |
| `project.yml` | XcodeGen spec → `Penlift.xcodeproj` |
| `scripts/probe-grbl.py` | CLI probe for `$I` / `$$` |
| `scripts/generate-hershey-fonts.py` | Rebuilds `CNCCore/Sources/CNCCore/Fonts/HersheyFontData.swift` from the Hershey font files |
| `scripts/send-gcode.py` | Headless G-code streamer |

## Build & run

```bash
cd /path/to/CNC-app
brew install xcodegen   # if needed
./scripts/generate-xcode.sh
open Penlift.xcodeproj
```

CLI checks / build:

```bash
swift test --package-path CNCCore
# Full macOS app (requires Xcode + XcodeGen on a Mac):
./scripts/build-mac.sh
# Or manually:
xcodegen generate --spec project.yml
xcodebuild -scheme Penlift -configuration Debug build
```

## iPhone and iPad

The `PenliftMobile` target builds the same workspace for iPhone and iPad (iOS 16 or later). It shares the Mac app's sources; Mac-only code is inside `#if os(macOS)`.

```bash
./scripts/build-ios.sh                # iOS Simulator build
./scripts/render-ios-snapshots.sh     # draw every screen at iPhone and iPad sizes → build/ios-snapshots
./scripts/build-ios.sh device         # compile for a device, unsigned
```

To run it on a device, open `Penlift.xcodeproj`, choose the `PenliftMobile` scheme and set a signing team.

**Connecting the plotter.** iPhone and iPad apps cannot open a USB serial cable, so there Penlift talks GRBL over TCP to a serial-to-Wi-Fi bridge wired to the controller (for example an ESP8266/ESP32 running a transparent serial bridge). Enter the bridge's address in Connect as `host` or `host:port`; port 23 is used when none is given. Without a bridge the app still opens and places artwork, but cannot check or move the plotter.

- The network link has been tested against a loopback GRBL stand-in only (`NetworkTransportTests`), **not against a plotter**. Validate jogging, homing, Hold, Stop and Emergency Stop on hardware before relying on it.
- A network link, like USB, does not confirm motor power.
- iOS suspends an app that leaves the screen. Penlift holds a running plot and stops a frame pass when that happens, and keeps the screen awake while a job runs. Resume the plot from the app.
- Wi-Fi can drop. The controller finishes what it has buffered and stops, and Emergency Stop needs the link, so keep the plotter's own power switch within reach. Penlift reaches the plotter again by itself and offers to [resume the plot](docs/plot-resume.md).

**Layout.** Below 700 pt wide or 480 pt tall (iPhone, iPad in Split View) the sidebar becomes a stage strip, each stage is one scrolling column, and the action bar is pinned at the bottom. Wider screens use the Mac layout with larger touch targets. Compose needs a wide screen and is not offered in the compact layout. Projects are saved and opened through Files as copies.

## Design studio

For making something to plot without a drawing program or an SVG file. **Prepare → Create a design** on the Mac, iPad and iPhone; **Edit design** reopens it later, and also works on an SVG you opened.

| Panel | What it adds |
|---|---|
| **Templates** | Thank-you card, birthday card, invitation, save the date, envelope, place card, gift tag, sign, note, certificate and menu. Each sets the paper size and lays out text and graphics to edit. |
| **Generate** | Describe a drawing and Claude draws it in pen lines: blueprint, patent drawing, floor plan or line art, split across the page's pens. Where Penlift accounts are switched on, signing in to Penlift is all it needs and no key is shown; your own Anthropic API key, or on the Mac a Claude Console sign-in, is there for those who choose it and is charged to that account. See [Pens and Generate](docs/pens-and-generate.md). |
| **Write** | Words written out by hand: typed or pasted text, a web page or a PDF, as they are or summarised first by Claude to a note, half a sheet or a full sheet. Runs on to further sheets when one is not enough. See [Write](docs/write.md). |
| **Form** | Fill in a printed form: its PDF or a photo of it shows behind the page, and the pen writes only your answers, ticks and signature. Reads the fields of a fillable PDF and saves a filled copy. See [Filling in a printed form](docs/form-filler.md). |
| **Text** | A heading, a line of text or handwriting, in 32 single-line letterings in four groups: 10 handwriting, 9 script, 4 print and 9 classic. Change the words, the lettering, the letter height and the alignment. |
| **Graphics** | Shapes, nature, celebration, frames and dividers, all drawn as pen lines. |
| **Draw** | Freehand lines with a finger, Apple Pencil, mouse or trackpad. |
| **Picture** | Traces a picture into pen lines, as an outline or a single line. |
| **Paper** | The paper sizes that fit the plotter's bed. |

On the paper: tap to select, drag to move (it snaps to the centre of the sheet), drag a corner to resize, drag the round handle to turn, and drag the side handle of text or a frame to change its width. Pinch to zoom in, up to eight times, and drag with two fingers to move the zoomed sheet; on a Mac, pinch on the trackpad and scroll, or use the zoom buttons in the corner of the paper (⌘+, ⌘− and ⌘0). Undo and Redo cover every step. With nothing selected, **Clear all** empties the paper. The studio is part of Prepare: the design is already the artwork, and **Use design** returns to Prepare, where it is placed, checked, framed and plotted like any other artwork. The studio itself sends nothing to the plotter.

Limits:

- The handwriting, script and print letterings cover English and accented Western European letters. The classic letterings cover English letters, digits and common punctuation only. Other scripts, including Arabic, have no shapes yet; the Text panel names the characters the pen would skip.
- The handwriting and script letterings are made of short straight pieces. At large letter heights the curves show their corners.
- Picture tracing suits dark line art on a light background: logos, signatures, scanned drawings. It does not shade photographs. Pictures are read from Photos or a file; there is no camera capture.
- Text is kept inside its box: the box widens, then the letters shrink, so the design never blocks a plot with overflowing text.
- The studio's screens are drawn in CI from fixture state. Its plots have **not been run on a plotter**; frame and check a design as you would any new artwork.

The handwriting, script and print letterings are the EMS single-line fonts from [gitlab.com/oskay/svg-fonts](https://gitlab.com/oskay/svg-fonts), created by Sheldon B. Michaels with SVG font conversion by Windell H. Oskay, and used under the SIL Open Font License 1.1. The font files are shipped unchanged in `CNCCore/Sources/CNCCore/Fonts/HandFonts`, with the licence in `OFL.txt`; each file names the open font it is a derivative of and that font's designer, and the Text panel lists them.

The classic letterings other than Penlift Stick are Hershey fonts. The Hershey Fonts were originally created by Dr. A. V. Hershey while working at the U. S. National Bureau of Standards. The format of the Font data in this distribution was originally created by James Hurt, Cognition, Inc., 900 Technology Park Drive, Billerica, MA 01821 (mit-eddie!ci-dandelion!hurt). The same acknowledgement is shown in the Text panel.

## Inkscape → Penlift workflow

1. In the app: **Inkscape Template…** (or menu) → save `TA4-workspace.svg` (390×200 mm).
2. Open the template in Inkscape. Set document units to **mm**. Draw on `Pen1` / `Pen2` layers.
3. **Path → Object to Path** before saving.
4. Open the SVG in Penlift (or drag onto the job pane). Enable **Watch job file** to reload on Save.
5. Different stroke colors / layers insert an `M0` pen-change pause — swap pens, then **Resume**.

Foreign G-code from Candle / plotter Inkscape extensions that uses `M3`/`M5`/`SM03` is rewritten to motor-Z moves on load.

## Handwriting pressure → Z

The TA-4 has no force sensor — pressure is approximated by **motor Z depth** after paper contact.

1. **Prepare → Open ink canvas** (with no artwork loaded). The canvas shows the bed in grey and the sheet of paper in white; sketch on the sheet, then **Use sketch** to make the drawing the artwork. **Edit sketch** in Prepare reopens it.
2. Draw with a stylus (recommended: Wacom / Sidecar Apple Pencil). Pressure modulates line weight in the canvas and `Z` in G-code.
3. Without a stylus, trackpad/mouse uses a **speed proxy** (faster strokes → lighter pressure).
4. Calibrate **Light Z** / **Hard Z** in Settings; use **Test pressure sweep** on the machine.
5. Soft markers and fountain pens respond better than hard ballpoints; a slightly springy pen holder helps.

SVG paths with varying `stroke-width` also map to pressure when imported. Save ink as `.ta4ink` or export SVG for Inkscape.

## Plot workspace

One window, four stages in the sidebar, and the same toolbar on every screen: connection status and **Emergency Stop** (⌘.).

| Stage | What it does |
|---|---|
| **Connect** | USB, 12 V motor power and the controller are confirmed separately. A USB connection alone never counts as motor power. With no plotter, **Try without a plotter** connects a simulated one. |
| **Prepare** | Create a design in the design studio, open or drop an SVG / G-code file, paste, sketch, or build a page. Place the artwork on the sheet, set the paper origin on the bed, review pen layers. |
| **Check** | Preflight. **Frame plot area** is refused until the artwork fits the sheet and the plotter is ready; **Align pen** seats the pen at its drawing height, with its tip resting on the paper, and draws a test mark; **Start plot** unlocks only after that and after a pen-raised frame pass has finished for this exact job. |
| **Plot** | Progress from acknowledged lines. **Pause plot** pauses, **Stop plot…** pauses and asks before ending the plot, then raises the pen once the plotter has acknowledged, **Emergency Stop** halts and resets the controller at once. |

With artwork loaded, the Prepare bar offers **Remove** (take the artwork off the page and choose again; a notice offers **Undo**), **Replace…** (open another file) and **Run preflight**. Removing artwork keeps the paper size, pen settings and paper origin, and is refused while a job is running.

Rules the workspace enforces:

- *Stopped* is shown only after the controller acknowledges the stop. Until then the screen says *Stopping*, and *Stop not confirmed* if no acknowledgement arrives.
- If the plotter stops answering mid-plot, the screen keeps the last reported progress, disables Resume, and sends nothing further.
- Artwork position is measured from the paper origin. Where the paper origin sits on the bed is a separate setting, made by jogging the raised pen to the sheet corner.

Each pen has a colour and a tip width as well as its speed and pressure, set under **Pen settings** in Prepare. Previews draw each line in its pen's colour and width, and a job with several pens pauses at each change and names the pen to load.

**Device tools** in the sidebar: **Move & calibrate** (jog pad, Home X/Y, pen heights, and the step-by-step plotter setup) and **Advanced** (controller check, unlock, soft/factory reset, axis invert, console). The design studio, Compose and the ink canvas open from Prepare.

Manual console/jog/probe stay locked while a job owns the serial port.

`Penlift --render-snapshots <directory>` draws the workspace screens from fixture state to PNG files and exits, without opening a port. CI uploads them as the `workspace-snapshots` artifact. The same run reads every screen the way VoiceOver and other assistive apps do, and ends with exit code 70, naming the screen and the view, if reading one crashes the app.

### Page composer quick start

1. **Prepare → Open Compose** → choose A4 / A5 / envelope / invitation / custom page size; place paper origin on the bed.
2. Add single-line text, SVG (true size), or handwriting; assign layers to pens (pressure, feed, passes).
3. Review draw/travel distance and ETA; enable **Optimize paths** to cut pen-up travel.
4. **Run preflight** opens the Check stage: **Frame plot area** (pen up), then **Start plot**.
5. For mail-merge: put `{name}` in text, **Import CSV…**, preview/skip pages, **Queue next page** (pauses for paper change).

## Plotter setup

**Move & calibrate → Set up → Start the setup**

Six steps, one question each. No setting numbers are asked for.

1. **Power** — confirm the plotter's power light is on. A USB link alone does not show that the motors have power.
2. **Direction** — Penlift moves the pen 10 mm along each rail. Say whether it went away from the switch or toward it. A rail that went toward its switch is turned around on the plotter (`$3`) and moved once more.
3. **Home** — one button. Penlift switches homing on (`$22`), sets both rails to home at their low end (`$23`), finds home and sets work zero there. If the pen runs away from a switch, say which rail and Penlift turns it around.
4. **Bed size** — move the raised pen to the far corner and save, or keep the size already saved. Penlift writes `$130`/`$131`, finds home again, and tries the plotter's soft limits (`$20`): they stay on when the pen can still lift and are switched off when the plotter refuses the lift.
5. **Pen** — lower and raise the pen; confirm it touches the paper and lifts clear.
6. **Finish** — a summary. If drawings come out the wrong size, draw two 100 mm lines, measure them, and Penlift corrects `$100`/`$101` and saves the bed again.

Every setting is read back from the plotter before the app shows it as changed. While measuring the bed the plotter's soft limits are off; the pen is never sent back past the home corner.

## Probe / stream (USB)

```bash
python3 -m pip install -r requirements.txt
python3 scripts/probe-grbl.py
python3 scripts/send-gcode.py path/to/job.gcode
```

In the app: Connect → Probe writes live settings into the session and console.

# Cutting with a knife

Penlift can cut as well as draw. A swivel (drag) knife goes in the pen holder, and a pen layer becomes a knife: its lines are cut instead of drawn.

## What you need

- **A swivel drag-knife holder**, the kind vinyl cutters use, that fits the pen clamp. Its blade trails behind the centre of the holder and turns to follow it. A fixed blade, such as a scalpel, cannot work: nothing turns it to face the cut.
- **A cutting mat** under the material, or the blade cuts the bed.
- **The blade's offset**, in millimetres. It is printed on the blade's packet: often 0.25 mm for a 45° blade and 0.5 mm for a 60° one.

## Setting a knife up

In Prepare, under **Pen settings**:

1. Pick **Knife** under Tool. The lines on that pen are now cut lines, shown dashed in the previews.
2. Pick a **Material**: Paper, Card, Vinyl, Fabric or Leather. This sets the cut speed, passes, pressure and overcut to a starting point.
3. Enter the **Blade offset**.
4. Press **Add test cut**, and cut it on a spare corner before the real job.

To use a pen and a knife on one sheet, add a second pen and make one of them the knife. The job pauses between them and asks for the tool by name, for example *Load Knife for card*.

## What Penlift does differently for a knife

- **Corners.** The blade's tip is not under the centre of the holder, so if the holder traced the drawing every corner would be cut short and rounded. Penlift keeps the holder one blade offset ahead of the tip, and at each corner swings it round the corner point while the tip stays put.
- **Overcut.** A closed shape is cut a little past its start, so the piece comes free.
- **Inside first.** Whatever lies inside a shape is cut before that shape, so nothing is cut from a piece that has already come loose.
- **Passes.** Each shape gets all its passes before the next shape is started.
- **One depth, one speed.** A cut has none of a pen's handwriting pressure or speed changes, and the stroke-direction setting does not apply.

The first cut after the knife is fitted, and the first after any pause, starts with the blade facing wherever it was left, which Penlift cannot know. That start can be up to two blade offsets out. On a closed shape the overcut goes over it again.

## Reading the test cut

The test cut is a 10 mm square with a triangle inside. Cut well, the triangle drops out and the square lifts away with sharp corners.

| What you see | Change |
|---|---|
| Corners rounded | Blade offset larger |
| Corners with small hooks or ears | Blade offset smaller |
| A piece hangs on at one point | More overcut |
| Not cut through | More cut pressure, then more passes |
| The mat is scored deeply | Less cut pressure, or less blade showing from the holder |
| The material drags or tears | Slower cut speed; for fabric, back it first |

How far the blade sticks out is set on the holder itself, not in Penlift. It should show a little more than the material is thick.

## Materials

The presets are starting points, not tested values: blades, holders and stock differ, and each is meant to be tuned with the test cut.

| Material | Speed (mm/min) | Passes | Pressure | Overcut (mm) |
|---|---|---|---|---|
| Paper | 1200 | 1 | 0.35 | 0.5 |
| Card | 800 | 2 | 0.55 | 1.0 |
| Vinyl | 1000 | 1 | 0.30 | 0.5 |
| Fabric | 600 | 2 | 0.60 | 1.5 |
| Leather | 300 | 4 | 0.80 | 1.5 |

- **Vinyl** is cut through to its backing, which is left whole. If the backing is cut too, lower the pressure.
- **Fabric** drags under a blade. Iron it onto freezer paper or a stabiliser first.
- **Leather:** thin leather only. A pen plotter presses lightly, so it may need more passes or not cut through at all.

## Limits

- The plotter sets the knife's height, not its force. Cut pressure moves the holder further down against its spring; it cannot press harder than the lift can.
- The plot preview and the job check show the path the holder takes, not the drawn line. It differs from the drawing by the blade offset, with a small arc at each corner. The design studio shows the drawing.
- Lines are cut as drawn. There is no tabbing to hold pieces in place, no nesting, and no kerf allowance.

## For developers

`DragKnife` in `CNCCore` does the work: `cutOrder`, `withOvercut`, `toolPath` and `plan`. `PageComposer` runs a knife layer through `DragKnife.plan` in place of the pen's stroke direction, handwriting planning and path optimiser. `DragKnifeTests` drags a simulated blade behind the planned holder path and checks that its tip stays on the drawn line; `KnifeRehearsal` drives the same through the app as part of `--render-snapshots`.

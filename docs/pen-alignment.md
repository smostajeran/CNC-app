# Pen alignment

A plotter's lift lowers the pen by a fixed distance. It sets a height, not a force, and
the clamp holds the pen rigidly. A pen fitted while the lift is raised sits wherever the
hand left it, and every stroke then drives it into the paper by the lift's travel. On a
Bachin 3C TA4 that is more than 4 mm, enough to crush a fineliner's tip in one plot.

So Penlift does not start a plot until the pen in the clamp has been seated: fitted with
the lift already down, its tip resting on the paper.

## Before a plot

Check shows **Align the pen** after preflight passes.

1. **Loosen the clamp first**, or take the pen out. A pen that is still clamped from
   before is pushed into the paper when the lift comes down.
2. Press **Align pen**. The head moves to the corner of the sheet nearest home that the
   drawing leaves free, and the lift comes down slowly to the seating height.
3. Let the pen's tip rest on the paper under its own weight and tighten the clamp. Do not
   press down. Press **Pen is seated**.
4. Penlift draws a 5 mm test mark beside that spot and raises the pen. Judge it:
   - **Looks good**: the pen is seated.
   - **Too faint** (or no mark at all): the drawing height goes down 0.1 mm and another
     mark is drawn 2 mm further in.
   - **Too heavy**: the drawing height goes up 0.1 mm and another mark is drawn.
5. Run the frame pass and start the plot.

**Already seated** skips the step for a pen that was seated at the lowered height earlier
and has not been touched. It moves nothing.

The pen is asked for again when a different pen starts the job, when its own pen heights
change, after a pen change during a plot, and whenever the plotter's position is lost:
a disconnect, Emergency Stop, or an alarm.

## Heights

| Height | On a 3C TA4 | What it is |
|---|---|---|
| Pen up | 5.0 mm | Travel height |
| Seating height | 0.5 mm | The lift holds here while the pen is seated; the tip touches the paper |
| Lowest drawing height | 0.0 mm | Full pressure: 0.5 mm of press |

- A pen's **pressure** setting moves its drawing height between the seating height (no
  pressure) and the lowest drawing height (full pressure). No setting lifts a seated pen
  off the paper, and none presses it more than 0.5 mm into it.
- The test mark is drawn at the lowest height the job goes to with that pen: the heaviest
  contact it will make.
- The nudge from a faint or heavy mark is limited to 0.5 mm down and 0.3 mm up, and never
  below the lowest drawing height. When there is no step left, or the margin has no room
  for another mark, the lift comes down again and the pen is seated a second time.
- The nudge belongs to that one seating. It is not saved with the plotter or the project.

## Soft landing

Every pen-down comes down fast to 1 mm above its drawing height and takes the last
millimetre at 300 mm/min (slower, if the pen itself draws slower). This adds about 0.2
seconds a stroke. The manual **Pen down** in Move & calibrate lands the same way, at the
seating height.

## Pen changes

A plot with several pens waits at each change with the lift **down at the seating
height**, over the same corner of the sheet. Take the old pen out, put the new one in
with its tip resting on the paper, tighten the clamp, and continue. The pen is raised
before the head moves on. No test mark is drawn at a pen change.

A plot that loses its link while it waits for a pen goes back to that corner and lowers
the lift again when it is resumed.

## Knives

A knife is seated the same way, blade resting on the material. No test mark is cut.

## G-code files

A G-code file sets its own pen heights. The pen is seated at the lowest height the file
names, which is where it draws, and that height cannot be nudged: a faint or heavy mark
means seating the pen again. A pen change in a file leaves the pen wherever the file's own
lines put it.

## Limits

- Penlift cannot sense the paper. The step depends on the pen being seated by hand.
- The pen is seated at one spot. A bed that is not level changes the pressure elsewhere
  on the sheet.
- When the drawing fills the sheet, there is no room for a test mark: the pen is seated
  in the corner and no mark is drawn. A resting tip can leave a dot there.

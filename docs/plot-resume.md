# Resuming a plot after the connection drops

A plot that loses its link to the plotter, a Wi-Fi drop on iPhone or iPad or a pulled
USB cable on the Mac, can go on from where it stopped instead of starting again on a
fresh sheet.

## What happens

1. **The link drops.** The Plot screen shows "Plotter connection lost" and keeps trying
   to reach the plotter again. The plotter finishes the few moves it had already been
   sent and stops. Keep clear of the carriage: Emergency Stop cannot reach a plotter
   that is offline, so its own power switch is the only stop.
2. **The plotter answers.** Penlift waits until it is still, then raises the pen. That
   is the only move it makes without being asked, and it makes it only for a plotter
   that is standing where the plot stopped.
3. **"Plot interrupted at 42%".** The preview shows what is plotted, the stroke that
   will be drawn again, and what remains. Check that the plotter's power light is on
   and the paper has not moved, then press **Resume plot**. **Start over** goes back to
   preflight instead.
4. **The plot goes on.** The head travels, pen raised, to the start of the interrupted
   stroke, draws that stroke again over itself, and carries on to the end. There is no
   new frame pass.

## If the plotter was switched off or moved

A plotter that restarted, or that is not where the plot stopped, no longer knows where
the pen is. The screen asks for **Find home** first; once the plotter is home, Resume is
offered. This needs home switches. A plotter without them can only start over.

## Rules

- **Which stroke is drawn again.** The plotter confirms each line when it has queued it,
  and after the link drops it still runs every line it received. Penlift cannot know
  exactly which line was the last, so it goes back to the travel move that begins the
  stroke holding the first unconfirmed line.
- **Pen changes.** A plot that was waiting for a pen when the link dropped asks for that
  pen again. A pen change that was finished is not repeated, and nothing drawn with the
  earlier pen is drawn again.
- **Knife.** The interrupted shape is cut again from its start.
- **Reaching the plotter again does not reset it.** An ordinary Connect resets the
  plotter, and a reset during a move locks it and loses its position.
- **Pressing Resume or Find home confirms motor power.** A link, USB or network, never
  shows that the motors have power.

## What is not resumed

- A plot ended by Emergency Stop, by Stop, or by an error from the plotter.
- A frame pass.
- A plot whose artwork, sheet or pen heights changed after it stopped.
- A job in inches or with relative moves, an imported G-code file whose strokes do not
  each begin with a pen-raised move to a named X and Y, or whose drawing moves rely on a
  feed rate set earlier in the file. Jobs Penlift composes itself can always be resumed.
- A plot whose app was closed. The interrupted plot is kept only while Penlift stays open.

## Limits

- A blot where the pen rested while the link was down stays on the paper.
- The interrupted stroke is inked twice along part of its length.
- After Find home the rest of the drawing can sit a fraction of a millimetre off, by as
  much as the home switches repeat.
- If the paper moved, the rest of the drawing is out of place. Penlift cannot see this.
- A plotter that reports its own machine zero is taken to have restarted, since that is
  where one wakes. Where work zero is machine zero, a plot that dropped in its very last
  moves is therefore asked to find home, or to start over.

## Tested

Against the simulated plotter: the resume point, the position check, the reconnect
without a reset, and three run-throughs of the app (link back to an untouched plotter,
plotter switched off meanwhile, link dropped at a pen change). Not yet tried on a real
plotter, over USB or Wi-Fi.

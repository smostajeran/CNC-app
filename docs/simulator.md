# The simulated plotter

Penlift can be used with no plotter. A simulated Bachin 3C TA4 is built into the app on
the Mac, iPad and iPhone: it answers as the plotter's controller does, its moves take the
time they would, and the preview shows what its pen draws.

It is for trying Penlift before a plotter arrives, for testers and reviewers who have
none, and for rehearsing a plot or a recovery without paper or a pen.

## Using it

1. On **Connect**, with no plotter connected, choose **Try without a plotter**.
2. Choose **Connect**. No cable, network address or motor power is asked for.
3. Carry on as with a real plotter: Find home, choose artwork, run preflight, align the
   pen, frame the plot area, and plot.

The top bar reads **Simulated**, never Connected. **Use a real plotter**, on the Connect
screen while the simulated one is not connected, goes back.

The simulated plotter has its own setup: a commissioned 3C TA4 with a 298 × 199 mm bed,
homing and soft limits on, and the pen up at 5 mm. The setup of a real plotter is put
aside while it is in use and is never changed or saved over by it.

## What it shows

- **The head travels.** A move takes its length over its speed: the feed it was given,
  or for a travel move the plotter's top speed, 5000 mm/min. Finding home takes longer
  from further away.
- **The sheet records ink.** A line appears only where the simulated pen's tip was at or
  below the paper while it moved, and it appears as it is drawn. It comes from the
  commands the plotter received, not from Penlift's plan, so a pen that never comes down
  far enough leaves a blank sheet, and a travel move made with the pen down leaves a line.
- **The paper is where the pen was seated.** **Pen is seated**, in Align pen, and
  **Continue** at a pen change fix the height at which the tip touches. Until a pen is
  seated, one is taken to be seated at the usual height.
- **The test mark** of Align pen is ink on the sheet like any other.

During a plot the preview's plotted part is this ink. Penlift's own count of what is
plotted runs ahead of it, by the moves the plotter has read and not yet made; on a real
plotter that count is all the preview has.

## The simulator's menu

Beside the status in the top bar (on an iPhone, under Tools ▸ Simulator):

- **Speed**: real time, 4× or 16×. A forty-minute plot can be watched in a few minutes.
  The head stays where it is when the speed changes.
- **Load a Fresh Sheet**: a blank sheet. The ink otherwise stays, as it would on paper,
  through a second plot, a reset and a switch-off.
- **Practise a Fault**:
  - *Lock the plotter (alarm)*: the plotter stops where it is and locks until unlocked.
  - *Drop the connection*: the link goes; the plotter finishes what it had read. A plot
    can then be [resumed](plot-resume.md).
  - *Switch the plotter off and on*: the link goes and the plotter forgets where it is.

## What it is not

- **It is GRBL 1.1h, not the 3C TA4's own Grbl_ESP32.** It is set up to behave as that
  plotter does, but a fault that lives in the real firmware will not show here.
- **It has no acceleration.** A plot runs about a tenth quicker than Penlift's estimate
  and than the real plotter.
- **Nothing physical can go wrong.** No lost steps, no slack belt, no dry pen, no paper
  that moved, no tip pressed too hard. A test mark always looks the same.
- **The link is not exercised.** USB and Wi-Fi are not involved.
- **It lasts as long as the app is open.** Quitting Penlift is switching it off: its
  position and its sheet are gone, and Penlift starts on a real plotter again.

## For developers

`SimulatedPlotter` (CNCCore) is the controller. `SimulatedPlotter()` is the quick,
fixed-timing one the tests and run-throughs use; `SimulatedPlotter.bachin3CTA4()` is the
one above, with `Timing.realistic`. `LinkTransport` opens it for the address
`SimulatedLink.path`. `skip(_:)` lets its own time pass at once, for tests.

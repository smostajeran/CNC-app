# Bachin 3C TA4 (Grbl_ESP32)

A newer TA4 than the one in [bachin-ta4.md](bachin-ta4.md): an ESP32 controller running **Grbl_ESP32**, with the rails the other way round. Penlift drives it with two profile settings, both set during Set up.

## What was measured

Measured on one unit, December 2026, over USB at 115200 baud (CH340 bridge, `/dev/cu.usbserial-*` on macOS). Opening the port does not reset the board.

| | |
|---|---|
| `$I` | `[VER:1.3b.20220516:]`, `[OPT:HBSW$#]`, `[MSG:Using machine:BACHIN-3C-TA4]` |
| Long rail (left–right, seen from the front) | the plotter's **Y** axis; its switch is at the right end |
| Short arm (front–back) | the plotter's **X** axis; its switch is at the back |
| Reach, switch to far stop | 301.4 mm (long rail) × 202.2 mm (short arm) |
| Soft-limit travel used | 298 × 199 mm (3 mm margin) |
| Scale | 100 steps/mm on both rails, checked with 100 mm gauge marks |
| Pen lift | Z stepper, no switch; 5 mm from up to down |
| Boot | comes up **Idle**, not locked, and takes wherever the head is as 0,0: always home first |
| Settings | written to flash as soon as they are set; no separate save |

Both end switches are at the positive ends, so this plotter homes toward positive X and Y (`$23=0`) and its home corner is the back right.

## Swapped rails (`axesSwapped`)

Penlift's bed X is the long rail. On this plotter that rail is motor Y, which no firmware setting can exchange. With **Swap rails** on, Penlift exchanges X and Y in every line it sends and every line it reads (`AxisSwap`): moves, jogs, arcs (`G2`↔`G3`, `I`↔`J`), work offsets, per-axis settings (`$100`↔`$101`, `$130`↔`$131`…), axis masks (`$3`, `$23`), and positions and switch states in reports. The console shows Penlift's own axes.

Set up finds it: in the **Direction** step, when the "left–right" test move goes front–back, answer **It moved front–back**. Penlift swaps the rails, reads the settings again, and asks for both rails to be tested again. The same switch is under **Advanced › Mirrored or backwards writing**.

The setup's Direction and Home steps then set `$3` and `$23` the way Penlift expects (home at the bed's low corner). Seen from the front, Penlift's page is turned 180° on the bed.

## Pen up at switch-on (`penUpAtPowerOn`)

The pen lift has no switch, so its height at switch-on is machine Z 0. While soft limits are on, Grbl_ESP32 lets it go down from there but never up (Z homes toward positive, so its range is minus the travel to 0). Penlift's usual heights (pen down at the switch-on height, pen up 5 mm above) would be refused.

With **Pen is up at switch-on** on, Penlift keeps the plotter's G54 Z offset at minus the pen-up height. Pen up (5) is then the switch-on height and pen down (0) is 5 mm below it, inside the soft limits. Before the first pen move of each connection Penlift reads the offset (`$#`) and writes it (`G10 L2 P1 Z…`) only if it differs. That also clears any Z offset other software left behind.

So: **switch the plotter on with the pen raised**, and seat the pen after a **Pen down**, tip resting on the paper.

Penlift turns this on by itself the first time it reads a Grbl_ESP32 `$I` on a profile that has not finished Set up. It is under **Advanced** as well.

## Where home is

Grbl_ESP32 puts the head at its home position (`$X/Home/Mpos`, 0) plus the pull-off after homing an axis toward negative, and lets that axis run from there up to its travel, as a GRBL build with `HOMING_FORCE_SET_ORIGIN` does. Its `$I` options never say so (`Z` is not listed), so Penlift reads it from where the first Home leaves the head: an axis that homed low and ended nearer 0 than minus half its travel counts up from home.

## Paper

The bed is 1 mm too shallow for the stock 297 × 200 mm A4 page. Compose offers **A4 landscape 297 × 199** and a **Full bed** page sized to the saved travel instead, and only on a bed where the stock ones do not fit.

## Not yet checked on the plotter

Everything above the measurements was checked against the simulated plotter in `CNCCore` tests, not on hardware. Before relying on it, run Set up on the real plotter and watch the first moves: the Direction answers, Find home, and the first Pen up / Pen down.

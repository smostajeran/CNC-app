# Pens and Generate

Two additions to Prepare and the design studio: pens that know their tip and colour, and a panel that asks Claude for a drawing.

## Pens

Each pen on the page has a name, a colour and a tip width, alongside its speed, passes, pressure and lift delay.

- **Where:** Prepare, under **Pen settings**. The colour is a row of ink swatches; the tip is a width in millimetres with common sizes from 0.1 to 1.0 mm. **Add pen** adds one there.
- **Previews** draw every line in its pen's colour, at its tip width to scale. A 0.7 mm marker looks broader than a 0.3 mm fineliner on the sheet, as it will on paper.
- **Pen changes:** a job that uses more than one pen pauses between them. The pause names the pen to load, for example *Load Fineliner 0.3 mm, blue*, and shows its colour and line.
- **On iPhone and iPad, a notification:** when the plot stops for a pen, Penlift posts a notification with a sound: *Swap the pen. Load Fineliner 0.3 mm, blue, then tap Continue.* It shows over the app, and stays on the lock screen and in Notification Centre until the plot goes on. Its **Continue** button opens Penlift and resumes the plot, the same as **Resume** on the Plot screen; tapping the notice itself only opens the app. Penlift asks to send notifications the first time a job with a pen change starts. A pause that is not for a pen notifies the same way, titled *Plot paused*.
- **In the studio**, the bar under the paper has a pen menu for the selected item.

A pen can also be a knife: see [Cutting with a knife](knife-cutting.md).

Limits:

- The tip width is for the preview and for Generate. It does not change the path: lines are not offset or thinned to allow for a broad tip, and filled shapes are still drawn as outlines.
- The plotter cannot change pens by itself. Every pen change is a pause and a pen swapped by hand.
- The notification comes from the iPhone or iPad that is running the plot, and the Mac app has none. A plot runs only while Penlift is on screen, so the notification is for someone who has stepped away from the phone, not for a phone that is doing something else. If notifications are refused in Settings, the pause still shows in the app.
- A pen's colour is a name and a swatch for people. The plotter draws with whatever pen is in the holder.

### Stroke direction

A pen held at a lean draws better one way than the other. Pulled, so the tip trails behind the pen body, it glides. Pushed, so the tip leads, a fountain nib digs in and skips. **Stroke direction**, at the bottom of **Pen settings**, sets which way each pen's strokes are drawn. It is set per pen.

| Choice | What it does | Cost |
|---|---|---|
| **Any** | Strokes are drawn the way the artwork gives them. This is the default. | None. |
| **Consistent** | Each stroke is drawn from the end that lets it finish further along the pull. No stroke is split. Lines start from the same side, as a hand draws them. | A little more pen-up travel. |
| **Pull only** | As Consistent, and a stroke that turns back is split at the turn, so the pen is never pushed. A circle becomes two arcs. | Extra pen lifts, and a join where a stroke was split. |

With Consistent or Pull only, four arrows choose which way the pen is pulled: toward the right, left, top or bottom of the bed preview. The pull belongs to the plotter, so it stays fixed to the bed when artwork is turned.

- Strokes that run across the pull, within about 10 degrees of square to it, are left alone.
- A turn-back shorter than 0.5 mm along the pull counts as a wobble and does not split a stroke.
- The stroke count, travel and time estimate include the extra lifts.

Limits:

- Penlift cannot tell which way the pen leans. Pick the arrow by drawing a short line in each direction and keeping the one that draws cleanest.
- Pull only still draws across the pull. A stub or italic nib draws those strokes at a different width.
- Consistent can still push for part of a stroke that doubles back. Use Pull only for a nib that must never be pushed.

## Generate

**Design studio → Generate.** Say what to draw, pick a style, and Claude draws it as pen lines for the paper and pens on the page.

| Style | What comes back |
|---|---|
| **Blueprint** | Views of the object with dimension lines, centre lines, a border and a title block. |
| **Patent drawing** | Numbered parts with leader lines and FIG. captions. |
| **Floor plan** | Walls, doors, room names and a scale bar. |
| **Line art** | A single-line illustration. |

The request carries the idea, the style, the drawing area inside the page margin, and the pens: their names, tip widths and colours. With two or more pens the broadest is given the outlines, border and title, and the finest the dimension lines, hatching and lettering.

Claude plans before it draws. While it does, the panel shows the latest line of its thinking and how long the wait has been, and **Cancel** stops it. If the planning uses up the whole reply, the panel says so and nothing is drawn; a simpler idea is quicker to plan.

While the reply arrives, the lines appear on the paper. When it is done the panel shows the line length, the plot time and the pen changes, and offers:

- **Place on page** adds the drawing, one item for each pen on that pen's layer. From there it is moved, resized, checked, framed and plotted like any other artwork. One Undo takes it off again.
- **Change it** asks for a change to the drawing on show, such as *add dimension lines*.
- **Try again** draws the same idea afresh. **New idea** goes back to the start.

### Connecting to Claude

The panel opens on signing in to a Penlift account. That is the way meant for most people: there is no key to make. Paying with a Claude account of your own is behind **Use my own Anthropic API key**, closed until you open it.

**Penlift's AI** (Mac, iPad and iPhone; only where Penlift accounts are switched on, see [accounts on the Sasan Platform](account/platform.md)). Sign in to your Penlift account in the panel with your email address and password, or create one there, and draw. There is no key to make and nothing to set up with Anthropic. Each account gets a small allowance of requests a day and a month, shown under the heading; when it is used, or the service's monthly budget is spent, Penlift says so and your own key still works. What you type is sent to the Penlift service, which adds the drawing instructions and passes it to Anthropic. The service records that a request was made and how large it was, never what it said. A saved key or a Claude sign-in takes over from it. See [the account contract](account/api-v1.md#penlifts-ai).

The other two use your own Claude Console account, and appear when **Use my own Anthropic API key** is opened.

**Sign in with Claude** (Mac). Opens the browser to sign in to the Claude Console; there is no key to copy. The sign-in is kept by `ant`, Anthropic's command-line tool, which has to be installed first:

```bash
brew install anthropics/tap/ant
```

Penlift starts `ant auth login` when you press the button, and before each request asks `ant` for a short-lived token. It does not read `ant`'s files and stores no token. **Use a key instead** stops Penlift using the sign-in; it does not sign `ant` out, because other tools on the Mac may share it.

Claude Code uses the same sign-in when its own login is missing. If Claude Code warns that its login is expiring or has ended, run `/login` there first, or it may switch to this sign-in and bill the Console organization.

**API key** (Mac, iPad and iPhone). Create a key at [platform.claude.com/keys/api-keys](https://platform.claude.com/keys/api-keys) and paste it into the panel. It is kept in the device's keychain, read only when a request is sent, and sent only to Anthropic. **Remove key** deletes it.

Either way:

- Each drawing, change and retry is a request to Anthropic, charged to the Console account's API credit. A claude.ai chat plan does not pay for it by itself. Some plans include monthly API credit that can be claimed; see [API credits for subscribers](https://platform.claude.com/docs/en/about-claude/api-credits-for-subscribers).
- Requests go to `api.anthropic.com` and nowhere else. They contain the idea, the style, the paper size and the pen list; a change request also contains the drawing being changed. Nothing about the plotter, the file or the person is sent.
- The model is `claude-opus-5-5`. If it declines a request, Anthropic's server-side fallback may answer with another Claude model.

Limits:

- These are drawings in the style of a blueprint, not engineering drawings. Dimensions and scales are decoration and are not measured from anything.
- Quality varies from one request to the next. Lettering is drawn in a single-line font and can crowd on a small sheet.
- Outlines only: no filled or shaded areas. Hatching is drawn as separate lines.
- A very detailed drawing can run out of room before it is finished. The panel says so and shows what was drawn.
- Signing in needs a Mac with `ant` installed. On iPad and iPhone only the key works.
- The panel and the sign-in are tested against scripted replies and a scripted sign-in. As of this writing **no request has been sent to Anthropic and no sign-in has been run** from Penlift, and no generated drawing has been plotted.

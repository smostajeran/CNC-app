# Pens (tip width, colour) and AI Generate — design

Approved in conversation on 2026-12-15. Two pieces, built in this order because the second uses the first.

## Why

Penlift plots with real pens, but a pen in the app has no tip width, its colour can only be changed in the old Compose view, and a multi-pen job pauses with "swap pen" without saying which pen. And there is no way to get from an idea to a plottable drawing: the studio offers text, built-in graphics, tracing and freehand only. The owner wants to type an idea and get blueprint-style line art, ready for the pens on the plotter.

## Goals

1. Every pen has a tip width (mm) and a colour, both edited in the main pen panel.
2. Previews show each line at its true width and colour.
3. A pen can be added from the pen panel itself.
4. The pen-change pause names the pen to load.
5. A Generate panel in the design studio turns a prompt and a style into line art, split across the page's pens, with a preview, refine, regenerate and place.

## Non-goals

- Engineering-accurate drawings: dimensions in generated art are decorative.
- Filled areas. Hatching is drawn as lines by the model, not computed from tip width.
- A hosted backend, accounts, or any key but the user's own.
- Automatic pen changing; the plotter has one pen holder.

## Anti-goals

- Generated art must never reach the plotter unchecked: it becomes ordinary page elements and goes through the existing preflight.
- The API key must not be written to the project file, UserDefaults, logs or the console.

## Approaches considered (generator)

1. **Claude writes SVG, Penlift parses a strict subset** (chosen). Models draw well in SVG; a strict subset (stroke-only shapes, groups per pen, optional single-line text) is small to parse and easy to validate. Text is drawn with Penlift's own stroke font, so labels are legible and plottable.
2. Claude returns JSON polylines. Trivial to parse, but models draw worse in raw coordinates, and curves cost many tokens.
3. Image generation, then trace. Reuses the tracer, but gives doubled outlines and no control of pens or line weights.

The call goes straight from the app to the Claude API with the user's own key, kept in the keychain. A relay server was rejected: it adds hosting and an account system for a single-owner app.

## Design

### Pens

- `PenPreset.tipWidthMm` (default 0.5; ballpoint 0.5, fineliner 0.3, fountain 0.6, marker 1.0; kept within 0.05–5). Older projects decode to the default.
- Pen panel (main workspace): colour swatches (eight common pen colours plus a custom colour), tip-width field with quick sizes, and **Add pen**, which adds a layer, selects it, and shows it in the panel even while empty.
- Studio canvas and bed preview stroke each layer at `tipWidthMm` × the view scale (never thinner than a hairline) in the pen's colour.
- The pen-change marker and the app's pause message carry a description built in one place: "Fineliner 0.3 mm, blue". Colour names come from the nearest of a small named palette.

### Generate

- **Core (CNCCore, tested):**
  - `GenerateStyle`: blueprint, patent drawing, floor plan, line art; each with drawing guidance.
  - `GeneratePrompt`: builds the system and user text from idea, style, drawable box (page minus margin, in mm) and the pens (number, tip width, colour, role: thickest = outlines, thinner = dimensions and hatching).
  - `GeneratedDesign.parse(reply:box:penCount:)`: takes the SVG out of the reply, reads the strict subset (`g id="pen-N"`, `path`, `line`, `polyline`, `polygon`, `rect`, `circle`, `ellipse`, `text`), flips Y, scales down if it overflows the box, and returns strokes per pen plus stats (line length, pen lifts). Throws a readable error when there is nothing to draw.
  - `ClaudeMessages`: builds the request body and reads the reply or the API's error message. No networking in the core.
- **App:**
  - `KeychainStore`: save, read, delete the key (`kSecClassGenericPassword`).
  - `GenerateSession` (on `AppModel`): states *no key / idle / working / result / failed*; holds the conversation so "refine" sends the previous SVG back with the follow-up; cancellable.
  - `StudioGeneratePanel`: prompt box, style chips, the pens it will use with Add pen, Generate; then preview, stats (length, estimated time, pen changes), a refine field, Regenerate and Place on page. Key entry sits in the panel until a key is saved, then moves behind "Change key".
  - Place on page: one artwork element per pen, on that pen's layer, at the positions the drawing gave them.

### Left to the builder

Exact palette, panel layout, model id (latest most capable Claude), token limits, and prompt wording.

## Testing

Core logic is unit-tested in `CNCCore` (pen coding, description, prompt contents, parser, request and reply handling). Views are checked by building both targets; the network call is exercised by hand with a real key.

## Added while building: sign in with Claude

Asked for during the build: not everyone has an API key, so the panel also offers a sign-in.

- A claude.ai chat plan cannot be used by another app to call the API. What Anthropic offers is a browser sign-in to the Claude Console through its `ant` tool, so that is what the panel uses.
- Mac only, and only where `ant` is installed; otherwise the panel shows how to install it. iPad and iPhone keep the key.
- Penlift starts `ant auth login`, and before each request asks `ant auth print-credentials --access-token` for a short-lived token, sent as `Authorization: Bearer`. It stores no token and does not read `ant`'s files.
- Leaving the sign-in in Penlift does not sign `ant` out, since Claude Code and other tools may share it.
- Drawings are still charged to the Console account's API credit.

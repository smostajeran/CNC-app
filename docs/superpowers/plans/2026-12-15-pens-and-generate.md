# Pens and AI Generate Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give every pen a tip width and an editable colour, name the pen at each pen change, and add a Generate panel that turns a prompt into blueprint-style line art split across the page's pens.

**Architecture:** All logic that can be tested lives in `CNCCore` (pen model, pen description, prompt building, SVG-subset parsing, Claude request and stream handling). The app adds a keychain store, one `URLSession` call, a session object on `AppModel`, and SwiftUI views. Generated art becomes ordinary `PathArtwork` page elements, so the existing preflight and plotting path is unchanged.

**Tech Stack:** Swift 6, SwiftUI, XCTest (`swift test --package-path CNCCore`), XcodeGen (`project.yml`), Claude Messages API over raw HTTPS (no Swift SDK exists).

**Spec:** `docs/superpowers/specs/2026-12-15-pens-and-generate-design.md`

## Global Constraints

- CI compiles `CNCCore` with Swift 6.0.3 on Linux: no Apple-only frameworks in `CNCCore` (Foundation only; `FoundationXML` import guard already used by the SVG code if XMLParser is needed).
- iOS deployment target 16.0; macOS code that is Mac-only stays inside `#if os(macOS)`.
- Old project files must still open: every new `Codable` field uses `decodeIfPresent` with a default.
- The API key is stored only in the keychain. It is never written to project files, `UserDefaults`, the console log, or error text.
- Claude calls: `POST https://api.anthropic.com/v1/messages`, headers `x-api-key`, `anthropic-version: 2026-10-21`, `anthropic-beta: server-side-fallback-2026-07-01`; body `model: "claude-opus-5-5"`, `max_tokens: 64000`, `stream: true`, `output_config.effort: "high"`, `fallbacks: "default"`. No `thinking`, `temperature`, `top_p`, or assistant prefill.
- Tip width: default 0.5 mm, kept within 0.05–5 mm. Quick sizes 0.1, 0.2, 0.3, 0.5, 0.7, 1.0.

## Review Focus

1. Reply with prose or a code fence around the SVG, or no SVG at all: the SVG is found if present; otherwise a readable "no drawing" error, never a crash.
2. Reply cut off at `max_tokens` (unclosed SVG): what was drawn so far is kept and the result is marked incomplete.
3. Drawing larger than the box or with a `viewBox` in other units: scaled down to fit, never placed off the page.
4. Model uses a pen number that does not exist, or elements outside any pen group: strokes go to the nearest valid pen, not dropped.
5. Wrong or revoked key (401), no credit (402), rate limit (429), overload (529), offline: each gives a plain message that says what to do; the key is not echoed.

---

### Task 1: Tip width on pens

**Files:** Modify `CNCCore/Sources/CNCCore/PageDocument.swift`; Test `CNCCore/Tests/CNCCoreTests/PenTipTests.swift`.

**Produces:** `PenPreset.tipWidthMm: Double` (init parameter `tipWidthMm: Double = 0.5`, clamped 0.05...5); presets ballpoint 0.5, fineliner 0.3, fountain 0.6, marker 1.0; `PenPreset.tipSizes: [Double]`; `PenPreset.inkPalette: [(name: String, hex: String)]`; `PenPreset.colorName: String` (nearest palette name, lower case); `PenPreset.summary: String` → `"Fineliner 0.3 mm, black"`.

- [ ] Tests: default and presets; clamping; decoding JSON without `tipWidthMm` gives 0.5; round trip keeps 0.3; `summary` for fineliner is `"Fineliner 0.3 mm, black"`; `colorName` of `#1B3A6B` is `"blue"`; an unparseable hex gives a summary without a colour.
- [ ] Run, watch fail, implement, run green, commit.

### Task 2: Pen change names the pen

**Files:** Modify `CNCCore/Sources/CNCCore/PageComposer.swift` (the `.penChange` labels in `mergeLayerJobs`), `CNCCore/Sources/CNCCore/GCodeParser.swift` or a new `PenChangeNote.swift`; Modify `Penlift/AppModel.swift`; Test `CNCCore/Tests/CNCCoreTests/PenChangeNoteTests.swift`.

**Produces:** `PenChangeNote.message(forComment line: String) -> String` → `"Load Fineliner 0.3 mm, black, then Resume"` when the G-code line carries a pen summary, else `"Pen change: swap pen, then Resume"`. Layer-to-layer changes carry `pen.summary` in the `.penChange` label.

- [ ] Tests: a two-layer page's job contains `.penChange("Fineliner 0.3 mm, black")`; the generated G-code pause line parses back to the load message; a bare `M0` gives the fallback.
- [ ] Run, watch fail, implement, run green; wire `AppModel.penChangeMessage` to it; commit.

### Task 3: Pen panel and true-width previews (app)

**Files:** Modify `Penlift/Workspace/StageViews.swift` (`PenLayerInspector`), `Penlift/AppModel.swift` (`addPenLayer` no longer needs Compose; new pens pick the next unused palette colour), `Penlift/Workspace/AppModel+Workspace.swift` (`plotLayers` keeps the selected empty layer), `Penlift/Studio/StudioCanvas.swift`, `Penlift/Workspace/BedPreview.swift`; new `Penlift/Workspace/PenSwatchPicker.swift`.

**Consumes:** Task 1. **Produces:** `PenSwatchPicker(hex: Binding<String>)`, `PenTipField(width: Binding<Double>)`; `PenStroke.lineWidth(tipMm:scale:) -> CGFloat` in `CNCCore`-free app code = `max(0.75, tipMm × scale)`.

- [ ] Build both targets; check the panel by running the Mac app.

### Task 4: Generator core

**Files:** Create `CNCCore/Sources/CNCCore/Generate/GenerateStyle.swift`, `GeneratePrompt.swift`, `GeneratedDesign.swift`; Tests `CNCCore/Tests/CNCCoreTests/GeneratePromptTests.swift`, `GeneratedDesignTests.swift`.

**Produces:**
- `enum GenerateStyle: String, CaseIterable, Sendable { case blueprint, patent, floorPlan, lineArt }` with `title`, `guidance`.
- `struct GeneratePen: Equatable, Sendable { number: Int; name: String; tipWidthMm: Double; colorName: String }`.
- `struct GenerateRequest: Equatable, Sendable { idea: String; style: GenerateStyle; widthMm: Double; heightMm: Double; pens: [GeneratePen] }`.
- `GeneratePrompt.system: String`; `GeneratePrompt.user(_ request: GenerateRequest) -> String`; `GeneratePrompt.refine(_ note: String) -> String`.
- `struct GeneratedDesign: Equatable, Sendable { widthMm, heightMm: Double; layers: [[[PlotPoint]]] (one polyline list per pen, index = pen number − 1); isComplete: Bool; var drawnLengthMm: Double; var strokeCount: Int; var pensUsed: Int }`.
- `GeneratedDesign.parse(reply: String, request: GenerateRequest, complete: Bool = true) throws -> GeneratedDesign`; `enum GenerateError: Error, LocalizedError { case noDrawing, emptyDrawing }`.
- `GeneratedDesign.artwork(forPen index: Int) -> (artwork: PathArtwork, originMm: PlotPoint)?` (lower-left origin within the box).

Parser rules: take the text from the first `<svg` to the last `</svg>` (or to the end when missing); element subset `g`, `path`, `line`, `polyline`, `polygon`, `rect`, `circle`, `ellipse`, `text`; pen from the nearest ancestor `g` whose `id` or `class` is `pen-N` (N clamped to 1...count; none → pen 1); `transform` on `g` and shapes honoured through the existing SVG affine code; coordinates in `viewBox` units mapped to the box in mm, Y flipped; uniform scale-down when the drawing overflows; `text` drawn with `SingleLineText` at `font-size` (default 3 mm), `text-anchor` start/middle/end; curves flattened by reusing `SVGToGCode.parsePathD`.

- [ ] Tests (each named for its behaviour): prompt names the box size, every pen with width and role, the style guidance and the idea; parse reads lines/rect/circle/path into mm with Y up; pen groups split layers; unknown pen clamps; ungrouped goes to pen 1; fenced reply with prose parses; no SVG throws `.noDrawing`; SVG with nothing drawable throws `.emptyDrawing`; oversized viewBox scales to fit; truncated reply parses what closed and `isComplete == false`; text becomes strokes inside the box; group transform applies; `artwork(forPen:)` origin and size match the pen's bounds.
- [ ] Run, watch fail, implement, run green, commit.

### Task 5: Claude request and stream handling (core)

**Files:** Create `CNCCore/Sources/CNCCore/Generate/ClaudeMessages.swift`; Test `CNCCore/Tests/CNCCoreTests/ClaudeMessagesTests.swift`.

**Produces:**
- `struct ClaudeTurn: Equatable, Sendable { role: Role (.user/.assistant); text: String }`.
- `ClaudeMessages.model = "claude-opus-5-5"`, `ClaudeMessages.endpoint: URL`, `ClaudeMessages.headers(apiKey:) -> [String: String]`.
- `ClaudeMessages.body(system: String, turns: [ClaudeTurn]) throws -> Data`.
- `struct ClaudeStream { mutating func consume(line: String); var text: String; var stopReason: String?; var failure: ClaudeFailure?; var isFinished: Bool }` (SSE `data:` lines: `content_block_delta`/`text_delta` appended; `message_delta.delta.stop_reason`; `error` events).
- `enum ClaudeFailure: Error, Equatable, LocalizedError { case badKey, noCredit, rateLimited, overloaded, refused, tooLong, offline, other(String) }`; `ClaudeFailure(status: Int, body: Data)`.

- [ ] Tests: body JSON has the constrained fields and no `thinking`/`temperature`; headers carry the key and versions; stream accumulates text across deltas and ignores thinking deltas and pings; `stop_reason` read; `max_tokens` → not complete; `refusal` → `.refused`; error event → failure; status 401/402/429/529 mapping; error text never contains the key.
- [ ] Run, watch fail, implement, run green, commit.

### Task 6: Key storage, session, Generate panel (app)

**Files:** Create `Penlift/Generate/KeychainStore.swift`, `Penlift/Generate/GenerateSession.swift`, `Penlift/Generate/StudioGeneratePanel.swift`, `Penlift/Generate/GeneratedPreview.swift`; Modify `Penlift/Studio/AppModel+Studio.swift` (`StudioPanel.generate`, `studioPlaceGenerated(_:)`), `Penlift/Studio/StudioPanels.swift`, `Penlift/AppModel.swift` (holds the session), `README.md`, `docs/` (a short page on Generate and the key).

**Consumes:** Tasks 1, 4, 5. **Produces:** `GenerateSession` (`@MainActor ObservableObject`): `state` (`.needsKey`, `.idle`, `.working(characters: Int)`, `.result(GeneratedDesign)`, `.failed(String)`), `generate(idea:style:)`, `refine(_:)`, `regenerate()`, `cancel()`, `saveKey(_:)`, `removeKey()`. Place: one artwork element per pen on that pen's layer, positions kept, one undo step.

- [ ] Build macOS and iOS targets; run the Mac app and walk the panel without a key (key entry, error path) and with a stubbed reply.

### Task 7: Verify and ship

- [ ] `swift test --package-path CNCCore` all green; `xcodebuild` macOS and iOS; `git diff --check`; push branch; open pull request on top of `ta4-3c-esp32`.

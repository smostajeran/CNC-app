import CNCCore
import SwiftUI
import UniformTypeIdentifiers

#if os(iOS)
import PhotosUI
#endif

/// Pen strokes turned into paths for thumbnails and the canvas. Paths are in
/// millimetres with Y up, as the plotter draws them.
@MainActor
enum StudioArt {
    struct Sample {
        let path: Path
        let widthMm: Double
        let heightMm: Double
    }

    private static var templates: [String: Path] = [:]
    private static var graphics: [String: Path] = [:]
    private static var fonts: [String: Sample] = [:]

    nonisolated static func path(_ polylines: [[PlotPoint]]) -> Path {
        var path = Path()
        for line in polylines where line.count > 1 {
            path.move(to: CGPoint(x: line[0].x, y: line[0].y))
            for point in line.dropFirst() {
                path.addLine(to: CGPoint(x: point.x, y: point.y))
            }
        }
        return path
    }

    /// A template as it lands on its own sheet.
    static func template(_ template: DesignTemplate, profile: MachineProfile) -> Path {
        if let cached = templates[template.id] { return cached }
        let page = template.applied(to: PageDocument(format: template.format), profile: profile)
        var lines: [[PlotPoint]] = []
        for element in page.elements {
            lines += DesignStudio.placedPolylines(of: element, profile: profile)
        }
        let made = path(lines)
        templates[template.id] = made
        return made
    }

    static func graphic(_ graphic: DesignGraphic) -> Path {
        if let cached = graphics[graphic.id] { return cached }
        let made = path(graphic.artwork.polylines)
        graphics[graphic.id] = made
        return made
    }

    /// A lettering style's name written in that style.
    static func sample(_ font: StrokeFont) -> Sample {
        if let cached = fonts[font.id] { return cached }
        let job = SingleLineText.plotJob(
            text: font.displayName,
            heightMm: 10,
            origin: PlotPoint(x: 0, y: 0),
            letterSpacing: font.naturalLetterSpacingEm,
            font: font
        )
        let lines = job.polylines
        let xs = lines.flatMap { $0.map(\.x) }
        let ys = lines.flatMap { $0.map(\.y) }
        let minX = xs.min() ?? 0
        let minY = ys.min() ?? 0
        let shifted = lines.map { $0.map { PlotPoint(x: $0.x - minX, y: $0.y - minY) } }
        let made = Sample(
            path: path(shifted),
            widthMm: max((xs.max() ?? 1) - minX, 1),
            heightMm: max((ys.max() ?? 1) - minY, 1)
        )
        fonts[font.id] = made
        return made
    }
}

/// Line art scaled to fit, the right way up.
struct StudioArtShape: Shape {
    let art: Path
    let widthMm: Double
    let heightMm: Double

    func path(in rect: CGRect) -> Path {
        let width = CGFloat(max(widthMm, 0.001))
        let height = CGFloat(max(heightMm, 0.001))
        let scale = min(rect.width / width, rect.height / height)
        let fit = CGAffineTransform(
            a: scale,
            b: 0,
            c: 0,
            d: -scale,
            tx: rect.midX - width * scale / 2,
            ty: rect.midY + height * scale / 2
        )
        return art.applying(fit)
    }
}

struct PanelHeading: View {
    let title: String
    var detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(WS.font(14, .semibold))
                .foregroundColor(WS.ink)
            if let detail {
                Text(detail)
                    .font(WS.font(12))
                    .foregroundColor(WS.steel)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The open panel's content.
struct StudioPanelContent: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        switch model.studioPanel {
        case .templates: StudioTemplatesPanel()
        case .generate: StudioGeneratePanel()
        case .write: StudioWritePanel()
        case .form: StudioFormPanel()
        case .text: StudioTextPanel()
        case .graphics: StudioGraphicsPanel()
        case .draw: StudioDrawPanel()
        case .picture: StudioPicturePanel()
        case .page: StudioPaperPanel()
        }
    }
}

// MARK: - Templates

private struct StudioTemplatesPanel: View {
    @EnvironmentObject private var model: AppModel

    private let columns = [GridItem(.adaptive(minimum: 118), spacing: 10, alignment: .top)]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PanelHeading(
                title: "Start from a template",
                detail: model.page.elements.isEmpty
                    ? "Pick one, then change the words and move things around."
                    : "A template replaces what is on the paper. Undo brings it back."
            )
            LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
                ForEach(DesignTemplates.all, id: \.id) { template in
                    card(template)
                }
            }
        }
    }

    private func card(_ template: DesignTemplate) -> some View {
        let fits = template.format.fits(on: model.machine)
        return Button {
            model.studioApplyTemplate(template)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                StudioArtShape(
                    art: StudioArt.template(template, profile: model.machine),
                    widthMm: template.format.widthMm,
                    heightMm: template.format.heightMm
                )
                .stroke(WS.ink, style: StrokeStyle(lineWidth: 0.8, lineCap: .round, lineJoin: .round))
                .aspectRatio(
                    CGFloat(template.format.widthMm / max(template.format.heightMm, 1)),
                    contentMode: .fit
                )
                .background(Color.white)
                .overlay(Rectangle().strokeBorder(Color(hex: 0xC9CEDB), lineWidth: 1))
                .frame(maxWidth: .infinity)
                .frame(height: 78)
                Text(template.name)
                    .font(WS.font(12, .semibold))
                    .foregroundColor(WS.ink)
                    .lineLimit(1)
                Text(fits ? template.summary : "Needs a larger plotter bed")
                    .font(WS.font(11))
                    .foregroundColor(WS.steel)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(hex: 0xEEF1F8)))
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .opacity(fits ? 1 : 0.5)
        }
        .buttonStyle(.plain)
        .disabled(!fits)
        .accessibilityLabel("\(template.name) template")
        // The label above replaces the tile's own text, so what the template is, and why
        // one is switched off, is given as its value: a screen reader says both.
        .accessibilityValue(fits ? template.summary : "Needs a larger plotter bed")
    }
}

// MARK: - Text

private struct StudioTextPanel: View {
    @EnvironmentObject private var model: AppModel
    /// The group of letterings being browsed. Nil shows the group of the text's own lettering.
    @State private var browsing: StrokeFont.Category?
    @State private var showsCredits = false

    private var selectedText: (text: String, style: TextBoxStyle)? {
        guard let element = model.studioSelection, case .textBox(let text, let style) = element.kind else {
            return nil
        }
        return (text, style)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Selected text comes first: on a phone the panel shows only its top.
            if let selected = selectedText {
                editor(text: selected.text, style: selected.style)
                adders
            } else {
                adders
                Text("Tap text on the paper to change its words, lettering and size.")
                    .font(WS.font(12))
                    .foregroundColor(WS.steel)
                    .fixedSize(horizontal: false, vertical: true)
            }
            credits
        }
        // Another piece of text starts in the group of its own lettering.
        .onChange(of: model.studioSelection?.id) { _ in browsing = nil }
    }

    /// The acknowledgements the fonts' licences ask for, and who drew each lettering.
    private var credits: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(HandFonts.acknowledgement)
            Button(showsCredits ? "Hide lettering credits" : "Show lettering credits") {
                showsCredits.toggle()
            }
            .buttonStyle(.plain)
            .foregroundColor(WS.accent)
            if showsCredits {
                ForEach(HandFonts.credits, id: \.self) { line in
                    Text(line)
                }
            }
            Text(StrokeFontLibrary.hersheyAcknowledgement)
        }
        .font(WS.font(10))
        .foregroundColor(WS.steel)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
    }

    private var adders: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelHeading(title: selectedText == nil ? "Add text" : "Add more text")
            ForEach(DesignStudio.TextPreset.allCases, id: \.rawValue) { preset in
                Button(preset.title) { model.studioAddText(preset) }
                    .buttonStyle(WorkspaceButtonStyle(height: 34, fontSize: 13, expands: true))
            }
        }
    }

    @ViewBuilder
    private func editor(text: String, style: TextBoxStyle) -> some View {
        let font = StrokeFontLibrary.resolve(style.fontName)
        let missing = TextLayoutEngine.missingGlyphs(in: text, font: font)

        VStack(alignment: .leading, spacing: 8) {
            PanelHeading(title: "Words")
            TextEditor(text: Binding(get: { text }, set: { model.studioSetText($0) }))
                .font(.system(size: WS.touch ? 16 : 14))
                .frame(height: 76)
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.white))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(WS.mist, lineWidth: 1))
                .accessibilityLabel("Words")
            if !missing.isEmpty {
                CalloutView(callout: Callout(
                    .warning,
                    "Some characters can’t be drawn",
                    "This lettering has no shape for \(missing.map { String($0) }.joined(separator: " ")), so the pen skips them. "
                        + (font.category == .classic
                            ? "The Handwriting, Script and Print letterings include accented letters. "
                            : "")
                        + "Other alphabets are not included yet."
                ))
            }
        }

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Letter height")
                    .font(WS.font(13))
                    .foregroundColor(WS.ink)
                Spacer(minLength: 4)
                sizeButton("minus", label: "Smaller letters", style: style, direction: -1)
                Text(String(format: "%.0f mm", style.fontSizeMm))
                    .font(WS.font(13, .medium))
                    .foregroundColor(WS.ink)
                    .frame(minWidth: 48)
                sizeButton("plus", label: "Larger letters", style: style, direction: 1)
            }
            Picker("Alignment", selection: Binding(
                get: { style.alignment },
                set: { model.studioSetAlignment($0) }
            )) {
                Text("Left").tag(CNCCore.TextAlignment.left)
                Text("Centre").tag(CNCCore.TextAlignment.center)
                Text("Right").tag(CNCCore.TextAlignment.right)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }

        VStack(alignment: .leading, spacing: 6) {
            PanelHeading(title: "Lettering", detail: "Every lettering is drawn in single pen lines.")
            let shown = browsing ?? font.category
            HStack(spacing: 5) {
                ForEach(StrokeFont.Category.allCases, id: \.rawValue) { category in
                    categoryButton(category, selected: category == shown)
                }
            }
            ForEach(StrokeFontLibrary.fonts(in: shown), id: \.id) { candidate in
                fontRow(candidate, selected: candidate.id == font.id)
            }
        }
    }

    private func categoryButton(_ category: StrokeFont.Category, selected: Bool) -> some View {
        Button {
            browsing = category
        } label: {
            Text(category.title)
                .font(WS.font(12, selected ? .semibold : .regular))
                .foregroundColor(selected ? WS.accent : WS.ink)
                .lineLimit(1)
                // Each name keeps its full size; the longest one takes the room it needs
                // and the others share what is left.
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 5)
                .frame(maxWidth: .infinity)
                .frame(height: WS.touch ? 36 : 26)
                .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Color(hex: 0xEBEFFF) : Color.white))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(selected ? WS.accent : WS.mist, lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(category.title) letterings")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func sizeButton(_ symbol: String, label: String, style: TextBoxStyle, direction: Double) -> some View {
        let size = style.fontSizeMm
        let step: Double = size < 10 ? 1 : (size < 30 ? 2 : 5)
        let next = min(max(size + direction * step, DesignStudio.smallestLetterMm), DesignStudio.largestLetterMm)
        return Button {
            model.studioSetLetterHeight(next)
        } label: {
            Image(systemName: symbol)
        }
        .buttonStyle(WorkspaceButtonStyle(height: 30, horizontalPadding: 10, fontSize: 12))
        .disabled(next == size)
        .accessibilityLabel(label)
    }

    private func fontRow(_ font: StrokeFont, selected: Bool) -> some View {
        let sample = StudioArt.sample(font)
        // Handwriting's loops and flourishes take up height, so its samples get more of it.
        let height: CGFloat = font.category == .classic ? 17 : 24
        let width = min(height * CGFloat(sample.widthMm / sample.heightMm), 190)
        return Button {
            model.studioSetFont(font)
        } label: {
            HStack(spacing: 8) {
                StudioArtShape(art: sample.path, widthMm: sample.widthMm, heightMm: sample.heightMm)
                    .stroke(
                        selected ? WS.accent : WS.ink,
                        style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round)
                    )
                    .frame(width: width, height: height)
                Spacer(minLength: 4)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(WS.accent)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: WS.touch ? 44 : 34)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 7).fill(selected ? Color(hex: 0xEBEFFF) : Color.white)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7).strokeBorder(selected ? WS.accent : WS.mist, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(font.displayName) lettering")
        .help(font.summary)
    }
}

// MARK: - Graphics

private struct StudioGraphicsPanel: View {
    @EnvironmentObject private var model: AppModel
    @State private var category: DesignGraphic.Category = .shapes

    private let columns = [GridItem(.adaptive(minimum: 60), spacing: 8)]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PanelHeading(title: "Add a graphic", detail: "Every graphic is drawn as pen lines.")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(DesignGraphic.Category.allCases, id: \.rawValue) { item in
                        chip(item)
                    }
                }
            }
            LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                ForEach(DesignGraphics.graphics(in: category), id: \.id) { graphic in
                    cell(graphic)
                }
            }
        }
    }

    private func chip(_ item: DesignGraphic.Category) -> some View {
        let selected = item == category
        return Button(item.rawValue) { category = item }
            .buttonStyle(.plain)
            .font(WS.font(12, .medium))
            .foregroundColor(selected ? .white : WS.ink)
            .padding(.horizontal, 11)
            .frame(height: WS.touch ? 36 : 26)
            .background(Capsule().fill(selected ? WS.accent : Color.white))
            .overlay(Capsule().strokeBorder(selected ? WS.accent : WS.mist, lineWidth: 1))
            .contentShape(Capsule())
    }

    private func cell(_ graphic: DesignGraphic) -> some View {
        Button {
            model.studioAddGraphic(graphic)
        } label: {
            StudioArtShape(
                art: StudioArt.graphic(graphic),
                widthMm: graphic.defaultWidthMm,
                heightMm: graphic.defaultHeightMm
            )
            .stroke(WS.ink, style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))
            .padding(9)
            .frame(maxWidth: .infinity)
            .frame(height: 60)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.white))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(WS.mist, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(graphic.name)
        .help(graphic.name)
    }
}

// MARK: - Draw

private struct StudioDrawPanel: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.studioDrawingActive {
                PanelHeading(
                    title: "Draw on the paper",
                    detail: WS.touch
                        ? "Drag a finger or Apple Pencil across the paper. Each line is smoothed a little."
                        : "Drag across the paper. Each line is smoothed a little."
                )
                Button("Undo last line") { model.studioUndo() }
                    .buttonStyle(WorkspaceButtonStyle(height: 34, expands: true))
                    .disabled(!model.canUndo)
                Button("Finish drawing") { model.studioFinishDrawing() }
                    .buttonStyle(WorkspaceButtonStyle(kind: .primary, height: 34, expands: true))
                Text("Finish to move, resize or turn what you drew.")
                    .font(WS.font(12))
                    .foregroundColor(WS.steel)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                PanelHeading(
                    title: "Drawing finished",
                    detail: "Drag it to move it, a corner to resize it, or the round handle to turn it."
                )
                Button("Keep drawing") { model.studioResumeDrawing(separately: false) }
                    .buttonStyle(WorkspaceButtonStyle(kind: .primary, height: 34, expands: true))
                Button("Start another drawing") { model.studioResumeDrawing(separately: true) }
                    .buttonStyle(WorkspaceButtonStyle(height: 34, expands: true))
            }
        }
    }
}

// MARK: - Picture

private struct StudioPicturePanel: View {
    @EnvironmentObject private var model: AppModel

    @State private var image: GrayImage?
    @State private var imageName = "Picture"
    @State private var mode: ImageTraceOptions.Mode = .outline
    @State private var automatic = true
    @State private var darkness = 0.5
    @State private var invert = false
    @State private var traced: PathArtwork?
    @State private var working = false
    @State private var problem: String?
    @State private var traceTask: Task<Void, Never>?
    #if os(iOS)
    @State private var photo: PhotosPickerItem?
    #endif

    private var options: ImageTraceOptions {
        ImageTraceOptions(mode: mode, threshold: automatic ? nil : darkness, invert: invert)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PanelHeading(
                title: "Trace a picture",
                detail: "Turns a logo, a signature or a line drawing into pen lines. Dark lines on a light background work best; photographs do not trace well."
            )
            choosers
            if let problem {
                CalloutView(callout: Callout(.warning, "That picture could not be used", problem))
            }
            if image != nil {
                settings
                preview
                Button("Add to design") { add() }
                    .buttonStyle(WorkspaceButtonStyle(kind: .primary, height: 34, expands: true))
                    .disabled(traced == nil || working)
            }
        }
        .onDisappear { traceTask?.cancel() }
    }

    @ViewBuilder
    private var choosers: some View {
        #if os(iOS)
        PhotosPicker(selection: $photo, matching: .images) {
            Text("Choose from Photos")
                .font(WS.font(13, .medium))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .frame(height: WS.controlHeight(34))
                .background(RoundedRectangle(cornerRadius: 7).fill(WS.accent))
        }
        .onChange(of: photo) { item in
            guard let item else { return }
            Task { @MainActor in
                let data = try? await item.loadTransferable(type: Data.self)
                use(data, name: "Photo")
            }
        }
        Button("Choose a file…") { chooseFile() }
            .buttonStyle(WorkspaceButtonStyle(height: 34, expands: true))
        #else
        Button("Choose a picture…") { chooseFile() }
            .buttonStyle(WorkspaceButtonStyle(kind: image == nil ? .primary : .secondary, height: 34, expands: true))
        #endif
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Lines", selection: $mode) {
                ForEach(ImageTraceOptions.Mode.allCases, id: \.rawValue) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .onChange(of: mode) { _ in retrace() }

            Toggle("Choose the darkness for me", isOn: $automatic)
                .font(WS.font(13))
                .onChange(of: automatic) { _ in retrace() }
            if !automatic {
                HStack(spacing: 8) {
                    Text("Less")
                        .font(WS.font(11))
                        .foregroundColor(WS.steel)
                    Slider(value: $darkness, in: 0.1...0.9, onEditingChanged: { editing in
                        if !editing { retrace() }
                    })
                    .accessibilityLabel("How much of the picture becomes line")
                    Text("More")
                        .font(WS.font(11))
                        .foregroundColor(WS.steel)
                }
            }
            Toggle("Light lines on a dark background", isOn: $invert)
                .font(WS.font(13))
                .onChange(of: invert) { _ in retrace() }
        }
    }

    @ViewBuilder
    private var preview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(Color.white)
            if let traced {
                StudioArtShape(
                    art: StudioArt.path(traced.polylines),
                    widthMm: traced.widthMm,
                    heightMm: traced.heightMm
                )
                .stroke(WS.ink, style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))
                .padding(10)
            } else {
                Text(working ? "Tracing…" : "No lines found. Try another darkness setting.")
                    .font(WS.font(12))
                    .foregroundColor(WS.steel)
                    .multilineTextAlignment(.center)
                    .padding(12)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 150)
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(WS.mist, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(traced == nil ? "No traced lines" : "Traced picture preview")
    }

    private func chooseFile() {
        FileDialogs.open(types: [.image], message: "Choose a picture to trace") { url in
            use(try? Data(contentsOf: url), name: url.deletingPathExtension().lastPathComponent)
        }
    }

    private func use(_ data: Data?, name: String) {
        guard let data, let decoded = StudioImage.gray(from: data) else {
            problem = "Penlift could not read it as a picture. Try a PNG or JPEG."
            return
        }
        problem = nil
        image = decoded
        imageName = name.isEmpty ? "Picture" : name
        retrace()
    }

    private func retrace() {
        traceTask?.cancel()
        guard let image else {
            traced = nil
            return
        }
        let options = self.options
        let width = max(model.page.format.widthMm * 0.6, 20)
        working = true
        traceTask = Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) {
                ImageTracer.trace(image, options: options, widthMm: width)
            }.value
            guard !Task.isCancelled else { return }
            traced = result
            working = false
        }
    }

    private func add() {
        guard let traced else { return }
        model.studioAddArtwork(traced, name: imageName)
    }
}

// MARK: - Paper

private struct StudioPaperPanel: View {
    @EnvironmentObject private var model: AppModel

    private var formats: [PageFormat] {
        var list = PageFormat.presets(for: model.machine)
        if !list.contains(model.page.format) { list.insert(model.page.format, at: 0) }
        return list
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PanelHeading(
                title: "Paper size",
                detail: "Sizes that fit this plotter’s bed. After a change, check the paper corner again in Prepare."
            )
            VStack(spacing: 6) {
                ForEach(formats) { format in
                    row(format)
                }
            }
            Button("Clear the design") { model.studioClearDesign() }
                .buttonStyle(WorkspaceButtonStyle(kind: .destructive, height: 34, expands: true))
                .disabled(model.page.elements.isEmpty)
                .help("Removes everything from the paper. Undo brings it back.")
        }
    }

    private func row(_ format: PageFormat) -> some View {
        let selected = format == model.page.format
        return Button {
            model.studioSetPaper(format)
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(format.name)
                        .font(WS.font(13, .medium))
                        .foregroundColor(WS.ink)
                    Text(String(format: "%.0f × %.0f mm", format.widthMm, format.heightMm))
                        .font(WS.font(11))
                        .foregroundColor(WS.steel)
                }
                Spacer(minLength: 4)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(WS.accent)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: WS.touch ? 48 : 42)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 7).fill(selected ? Color(hex: 0xEBEFFF) : Color.white)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7).strokeBorder(selected ? WS.accent : WS.mist, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(format.name)
        .accessibilityValue(selected ? "Selected" : "")
    }
}

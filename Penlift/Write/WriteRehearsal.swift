import CNCCore
import CoreGraphics
import CoreText
import Foundation

/// Answers Write's links from a script instead of the network, and keeps what was asked.
@MainActor
final class ScriptedFetcher: WriteFetcher {
    var answers: [String: Result<WriteFetched, WriteFetchFailure>]
    private(set) var asked: [URL] = []

    init(_ answers: [String: Result<WriteFetched, WriteFetchFailure>] = [:]) {
        self.answers = answers
    }

    func fetch(_ url: URL) async throws -> WriteFetched {
        asked.append(url)
        return try (answers[url.absoluteString] ?? .failure(.status(404))).get()
    }
}

/// Words the fixtures and the rehearsal write.
enum WriteSample {
    static let note = "Back at six.\nThe soup is on the stove — help yourself.\nLove, S"

    static let article = """
    <html><head><title>Seating a pen</title></head><body><nav><a href="/">Home</a></nav>
    <article><h1>Seating a pen</h1>
    <p>A plotter&rsquo;s lift lowers the pen by a fixed distance and does not feel the paper.</p>
    <p>Seat the pen at its drawing height before a plot, and every stroke lands with the same light pressure.</p>
    </article><footer>Example</footer></body></html>
    """

    static let articleWords = "Seating a pen\nA plotter’s lift lowers the pen by a fixed distance and does not feel the paper.\n"
        + "Seat the pen at its drawing height before a plot, and every stroke lands with the same light pressure."

    /// As a model might reply: a little Markdown has crept in.
    static let summaryReply = "- The lift lowers the pen a **fixed** distance.\n* Seat the pen first for even pressure."
    static let summary = "- The lift lowers the pen a fixed distance.\n- Seat the pen first for even pressure."

    static func long(paragraphs: Int) -> String {
        let sentence = "The pen is seated at its drawing height before the plot begins, so every stroke lands with the same light pressure."
        return (1...paragraphs).map { "Paragraph \($0). " + Array(repeating: sentence, count: 5).joined(separator: " ") }
            .joined(separator: "\n")
    }

    /// A one-page PDF with these lines of real text, or a blank page with none.
    static func pdf(lines: [String]) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        context.beginPDFPage(nil)
        let font = CTFontCreateWithName("Helvetica" as CFString, 12, nil)
        for (index, text) in lines.enumerated() where !text.isEmpty {
            let attributed = NSAttributedString(
                string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]
            )
            context.textPosition = CGPoint(x: 72, y: 770 - CGFloat(index) * 16)
            CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
        }
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }
}

/// Uses the Write panel the way a person would, against scripted links and replies:
/// nothing is fetched from the web and nothing is sent to Anthropic.
@MainActor
enum WriteRehearsal {
    static let key = "sk-ant-rehearsal-not-a-real-key"

    static func run(on model: AppModel) async -> [String] {
        var failures: [String] = []
        func expect(_ passed: Bool, _ step: String) {
            if !passed { failures.append(step) }
        }
        let session = model.write
        let fetcher = ScriptedFetcher()
        let transport = ScriptedTransport()
        let store = MemoryKeyStore()
        model.generate.use(store: store, transport: transport)
        session.use(fetcher: fetcher)
        model.openStudio(.write)
        let format = model.page.format
        func settle() async {
            for _ in 0..<800 where session.isWorking {
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
        }
        func writing() -> [PageElement] {
            model.page.elements.filter { $0.name.hasPrefix("Writing") }
        }
        func words(of element: PageElement?) -> String? {
            guard let element, case .textBox(let text, _) = element.kind else { return nil }
            return text
        }

        // Words as they are: nothing is fetched and nothing is sent.
        expect(!session.canStart, "Write could start with nothing to write")
        session.typed = WriteSample.note
        model.studioStartWriting()
        expect(session.stage == .review, "pasted words were not shown for review: \(session.stage)")
        expect(session.draft == WriteSample.note, "the words changed on the way in")
        expect(!session.draftIsSummary, "words written as they are were called a summary")
        expect(session.laid(on: format).sheets.count == 1, "a short note took more than one sheet")
        let before = model.page.elements.count
        model.studioPlaceWriting()
        expect(model.page.elements.count == before + 1, "placing did not add one item")
        if let placed = writing().first, case .textBox(let text, let box) = placed.kind {
            expect(placed.name == "Writing", "a single sheet is named \(placed.name)")
            expect(text == "Back at six.\nThe soup is on the stove - help yourself.\nLove, S"
                || text == WriteSample.note, "the placed words are wrong: \(text)")
            expect(box.fontName == WriteStyle.defaultFontName, "the handwriting is \(box.fontName)")
            expect(abs(placed.frameOriginPaper.x - session.style.marginMm) < 0.01, "the writing does not start at the left margin")
            expect(
                abs(placed.frameOriginPaper.y + placed.heightMm - (format.heightMm - session.style.marginMm)) < 0.01,
                "the writing does not start at the top margin"
            )
            expect(model.selectedElementID == placed.id, "the placed writing is not selected")
        } else {
            expect(false, "no text box was placed")
        }
        expect(!model.page.hasTextOverflow(), "the placed writing overflows its box")
        expect(session.sheetToPlace(on: format) == nil, "the only sheet can be placed twice")
        expect(fetcher.asked.isEmpty && transport.requests.isEmpty, "writing pasted words reached the network")
        model.undoDocument()
        expect(model.page.elements.count == before, "Undo did not take the writing off")

        // More than a sheet: one sheet at a time, each taking the place of the last.
        session.startOver()
        session.typed = WriteSample.long(paragraphs: 14)
        model.studioStartWriting()
        let sheets = session.laid(on: format).sheets
        expect(sheets.count > 1, "fourteen long paragraphs fitted one sheet")
        model.studioPlaceWriting()
        expect(writing().map(\.name) == ["Writing, sheet 1 of \(sheets.count)"], "sheet 1 is named \(writing().map(\.name))")
        expect(!model.page.hasTextOverflow(), "sheet 1 overflows")
        expect(model.artworkFit == .fits, "a full sheet of writing does not fit the paper: \(model.artworkFit)")
        expect(
            (writing().first?.frameOriginPaper.y ?? 0) >= session.style.marginMm - 0.01,
            "sheet 1 runs below the bottom margin"
        )
        model.studioPlaceWriting()
        expect(writing().map(\.name) == ["Writing, sheet 2 of \(sheets.count)"], "sheet 2 did not replace sheet 1: \(writing().map(\.name))")
        expect(sheets.count > 1 && words(of: writing().first) == sheets[1], "sheet 2 holds the wrong words")
        model.undoDocument()
        expect(words(of: writing().first) == sheets.first, "Undo did not bring sheet 1 back")
        model.undoDocument()

        // Larger letters take more sheets, and the count starts again.
        session.style.size = .large
        expect(session.laid(on: format).sheets.count > sheets.count, "larger letters did not need more sheets")
        expect(session.sheetToPlace(on: format)?.number == 1, "changing the size did not start from sheet 1")
        session.style.size = .medium

        // A link to a page.
        session.startOver()
        session.source = .link
        session.link = "example.com/seating"
        fetcher.answers = ["https://example.com/seating": .success(.page(WriteSample.article))]
        model.studioStartWriting()
        expect(session.stage == .reading, "opening a link showed no progress")
        await settle()
        expect(fetcher.asked.map(\.absoluteString) == ["https://example.com/seating"], "the link opened was \(fetcher.asked)")
        expect(session.stage == .review && session.draft == WriteSample.articleWords, "the article was read as: \(session.draft)")
        expect(transport.requests.isEmpty, "writing a page out sent something to Claude")

        // Links that cannot be read.
        session.startOver()
        session.link = "https://youtu.be/jNQXAC9IVRw"
        model.studioStartWriting()
        expect(session.notice?.kind == .video && session.stage == .compose, "a YouTube link was not explained")
        expect(fetcher.asked.count == 1, "a YouTube link was fetched")
        session.pasteInstead()
        expect(session.source == .text && session.notice == nil, "Paste the transcript did not go to Text")
        session.source = .link
        session.link = "not a link"
        model.studioStartWriting()
        expect(session.notice?.kind == .problem && fetcher.asked.count == 1, "words that are no address were opened")
        session.link = "https://192.168.4.1/"
        model.studioStartWriting()
        expect(session.notice?.kind == .problem && fetcher.asked.count == 1, "an address on the local network was opened")
        session.link = "https://example.com/gone"
        model.studioStartWriting()
        await settle()
        expect(session.stage == .compose && session.notice?.text.contains("404") == true, "a missing page was not reported")
        fetcher.answers["https://example.com/empty"] = .success(.page("<html><body><script>app()</script></body></html>"))
        session.link = "https://example.com/empty"
        model.studioStartWriting()
        await settle()
        expect(session.notice?.title == "No words found on that page", "a page with no words: \(String(describing: session.notice))")

        // A summary with nothing to pay for it.
        session.source = .text
        session.typed = WriteSample.articleWords
        session.summarise = true
        session.length = .note
        session.form = .points
        model.studioStartWriting()
        await settle()
        expect(session.notice?.kind == .needsClaude && session.stage == .compose, "a summary without a key was not explained")
        expect(transport.requests.isEmpty, "a summary was requested without a key")

        // A summary.
        _ = store.save(key)
        transport.replies = [.drawing(WriteSample.summaryReply)]
        model.studioStartWriting()
        expect(session.stage == .summarising(characters: 0), "asking for a summary showed no progress")
        await settle()
        expect(session.stage == .review && session.draftIsSummary, "no summary came back: \(session.stage) \(String(describing: session.notice))")
        expect(session.draft == WriteSample.summary, "the summary reads: \(session.draft)")
        let sent = transport.requests.last
        expect(sent?.url?.host == "api.anthropic.com", "the summary request did not go to Anthropic")
        expect(sent?.value(forHTTPHeaderField: "x-api-key") == key, "the summary request did not carry the key")
        let body = (sent?.httpBody).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        expect(body["system"] as? String == WritePrompt.system, "the summary request has the wrong standing instructions")
        let asked = ((body["messages"] as? [[String: Any]])?.first?["content"] as? String) ?? ""
        let target = WriteRequest(
            source: "", length: .note, form: .points, wordsPerSheet: WriteLayout.wordsPerSheet(on: format, style: session.style)
        ).targetWords
        expect(asked.contains("about \(target) words"), "the length asked for does not follow the sheet: \(asked.prefix(120))")
        expect(asked.contains("starting with \"- \""), "key points were not asked for")
        expect(asked.contains("<material>\n\(WriteSample.articleWords)\n</material>"), "the words were not sent as fenced material")
        model.studioPlaceWriting()
        expect(words(of: writing().first) == WriteSample.summary, "the summary was not placed")
        model.undoDocument()

        // A summary that fails leaves what was typed.
        session.startOver()
        transport.replies = [.error(status: 529, type: "overloaded_error")]
        model.studioStartWriting()
        await settle()
        expect(session.stage == .compose && session.notice?.title == "No summary this time", "a failed summary was not reported")
        expect(session.typed == WriteSample.articleWords, "a failed summary lost what was typed")
        transport.replies = [.error(status: 401, type: "authentication_error")]
        model.studioStartWriting()
        await settle()
        expect(session.notice?.kind == .needsClaude, "a rejected key did not point to Generate")

        // Cancel while waiting.
        transport.replies = [.hold]
        let sentBefore = transport.requests.count
        model.studioStartWriting()
        for _ in 0..<200 where transport.requests.count == sentBefore {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        expect(session.isWorking, "a slow summary did not stay waiting")
        session.cancel()
        expect(session.stage == .compose && session.notice == nil, "Cancel did not return to the form")
        session.summarise = false

        // A PDF.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("write-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Seating a pen.pdf")
        try? WriteSample.pdf(lines: [
            "The lift lowers the pen by a fixed distance and does not feel the",
            "paper, so the pen is seated first.",
            "",
            "A second paragraph follows it.",
        ]).write(to: file)
        session.source = .pdf
        expect(!session.canStart, "Write could start with no PDF chosen")
        session.choose(pdf: file)
        await settle()
        expect(session.file?.name == "Seating a pen" && session.file?.pages == 1, "the PDF was read as \(String(describing: session.file))")
        expect(
            session.file?.text.contains("does not feel the paper, so the pen is seated first.") == true,
            "the PDF's lines were not joined: \(session.file?.text ?? "nothing")"
        )
        model.studioStartWriting()
        expect(session.stage == .review && session.draft.contains("A second paragraph follows it."), "the PDF's words were not shown")
        session.startOver()
        let blank = folder.appendingPathComponent("Blank.pdf")
        try? WriteSample.pdf(lines: []).write(to: blank)
        session.choose(pdf: blank)
        await settle()
        expect(session.file == nil && session.notice?.title == "No words found in this PDF", "a PDF with no words was accepted")
        session.choose(pdf: folder.appendingPathComponent("Missing.pdf"))
        await settle()
        expect(session.notice?.title == "This PDF could not be opened", "a missing PDF was not reported")
        fetcher.answers["https://example.com/paper.pdf"] = .success(.pdf((try? Data(contentsOf: file)) ?? Data()))
        session.source = .link
        session.link = "https://example.com/paper.pdf"
        model.studioStartWriting()
        await settle()
        expect(session.stage == .review && session.draft.contains("the pen is seated first."), "a link to a PDF was not read")

        // What the pen cannot draw.
        session.draft = "Pens 笔 and ink"
        expect(session.laid(on: format).dropped == ["笔"], "a character with no shape was not reported")
        expect(session.laid(on: format).sheets == ["Pens and ink"], "a character with no shape was not left out")

        session.startOver()
        return failures
    }
}

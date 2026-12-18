import CNCCore
import Foundation

/// One piece of writing: where its words come from, whether they are summarised first,
/// and the words themselves until they are placed on the sheet.
@MainActor
final class WriteSession: ObservableObject {
    enum Source: String, CaseIterable, Identifiable {
        case text, link, pdf

        var id: String { rawValue }

        var title: String {
            switch self {
            case .text: return "Text"
            case .link: return "Link"
            case .pdf: return "PDF"
            }
        }
    }

    enum Stage: Equatable {
        /// Choosing the source and how it is written.
        case compose
        /// Opening the link or the file.
        case reading
        /// Waiting for the summary; `characters` of it have arrived.
        case summarising(characters: Int)
        /// The words are ready to change and to place.
        case review
    }

    struct Notice: Equatable {
        enum Kind: Equatable {
            case problem
            /// Nothing to pay for a summary with: Generate holds the key and the sign-in.
            case needsClaude
            /// A YouTube link: its words have to be pasted.
            case video
        }

        var kind: Kind
        var title: String
        var text: String
    }

    struct File: Equatable {
        var name: String
        var text: String
        var pages: Int
        var title: String?
    }

    /// The words divided over sheets, and what the lettering could not draw.
    struct Laid: Equatable {
        var sheets: [String]
        var dropped: [Character]
    }

    @Published var source: Source = .text
    @Published var typed = ""
    @Published var link = ""
    @Published private(set) var file: File?
    @Published var summarise = false
    @Published var length: WriteLength = .halfSheet
    @Published var form: WriteForm = .paragraphs
    @Published var style = WriteStyle() { didSet { if style != oldValue { nextSheet = 0 } } }
    @Published private(set) var stage: Stage = .compose
    @Published private(set) var notice: Notice?
    /// The words to write. They can be changed until they are placed.
    @Published var draft = "" { didSet { if draft != oldValue { nextSheet = 0 } } }
    @Published private(set) var draftIsSummary = false
    /// The source was longer than is sent, so the summary covers its first part only.
    @Published private(set) var sourceWasCut = false
    /// The sheet that goes on the page next, counted from 0.
    @Published private(set) var nextSheet = 0
    @Published private(set) var thought: String?
    @Published private(set) var workingSince: Date?

    /// The text box on the page from the sheet placed last; the next sheet replaces it.
    private(set) var placedElementID: UUID?

    private var fetcher: WriteFetcher
    private var task: Task<Void, Never>?
    /// Counts starts, so the answer to one that was cancelled or replaced is ignored.
    private var run = 0
    private var laid: (draft: String, style: WriteStyle, format: PageFormat, value: Laid)?

    init(fetcher: WriteFetcher = NetworkWriteFetcher()) {
        self.fetcher = fetcher
    }

    /// Swaps how links are opened. For fixtures and rehearsals.
    func use(fetcher: WriteFetcher) {
        cancel()
        self.fetcher = fetcher
    }

    /// Shows a stage without opening or sending anything. For the fixtures.
    func stage(_ stage: Stage, draft: String = "", summary: Bool = false, thought: String? = nil, since: Date? = nil) {
        self.draft = draft
        draftIsSummary = summary
        self.thought = thought
        workingSince = since
        self.stage = stage
    }

    /// Shows a notice without doing anything. For the fixtures.
    func show(_ notice: Notice) {
        self.notice = notice
    }

    var isWorking: Bool {
        switch stage {
        case .reading, .summarising: return true
        case .compose, .review: return false
        }
    }

    var canStart: Bool {
        guard !isWorking else { return false }
        switch source {
        case .text: return !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .link: return !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .pdf: return file != nil
        }
    }

    // MARK: - Reading

    /// Reads the chosen source and either shows its words or asks for a summary of them.
    func start(on format: PageFormat, paying generate: GenerateSession) {
        guard canStart else { return }
        notice = nil
        run += 1
        let id = run
        switch source {
        case .text:
            proceed(with: typed, title: nil, on: format, paying: generate, run: id)
        case .pdf:
            guard let file else { return }
            proceed(with: file.text, title: file.title ?? file.name, on: format, paying: generate, run: id)
        case .link:
            switch WriteLink.read(link) {
            case .none:
                notice = Notice(
                    kind: .problem, title: "That is not a web address",
                    text: "Enter a link to a page on the web, or paste the words under Text."
                )
            case .video:
                notice = Self.videoNotice
            case .web(let url):
                open(url, on: format, paying: generate, run: id)
            }
        }
    }

    static let videoNotice = Notice(
        kind: .video, title: "YouTube videos cannot be read directly",
        text: "YouTube does not let other apps read a video’s captions. Open the video, choose Show transcript, "
            + "copy it, and paste it under Text."
    )

    private func open(_ url: URL, on format: PageFormat, paying generate: GenerateSession, run id: Int) {
        stage = .reading
        workingSince = Date()
        let fetcher = self.fetcher
        task = Task { [weak self] in
            var found: (text: String, title: String?)?
            var problem: Notice?
            do {
                switch try await fetcher.fetch(url) {
                case .page(let html):
                    let page = await Task.detached { ReadableText.page(html: html) }.value
                    found = (page.text, page.title)
                case .pdf(let data):
                    let read = try await Task.detached { try WritePDF.read(data: data) }.value
                    found = (read.text, read.title)
                }
                try Task.checkCancellation()
            } catch is CancellationError {
                return
            } catch let failure as WriteFetchFailure {
                problem = Self.notice(for: failure)
            } catch let failure as WritePDF.Failure {
                problem = Self.notice(for: failure)
            } catch let error as URLError where error.code == .cancelled {
                return
            } catch {
                problem = Notice(
                    kind: .problem, title: "Could not open that link",
                    text: "Check the address and the internet connection, then try again."
                )
            }
            guard let self, self.run == id else { return }
            self.task = nil
            if let problem {
                self.settle(problem)
            } else if let found, !found.text.isEmpty {
                self.proceed(with: found.text, title: found.title, on: format, paying: generate, run: id)
            } else {
                self.settle(Notice(
                    kind: .problem, title: "No words found on that page",
                    text: "The page may need a sign-in, or it builds itself as it loads. Copy its words and paste them under Text."
                ))
            }
        }
    }

    private static func notice(for failure: WriteFetchFailure) -> Notice {
        switch failure {
        case .status(let code):
            return Notice(
                kind: .problem, title: "The site did not give the page",
                text: "It answered with error \(code). The page may be gone or need a sign-in. "
                    + "Copy its words and paste them under Text."
            )
        case .tooLarge:
            return Notice(kind: .problem, title: "That is too large to read", text: "Write reads pages and PDFs up to 25 MB.")
        case .notText:
            return Notice(
                kind: .problem, title: "That link is not a page of words",
                text: "It leads to a picture, a video or a download. Write reads web pages and PDFs."
            )
        }
    }

    private static func notice(for failure: WritePDF.Failure) -> Notice {
        switch failure {
        case .locked:
            return Notice(
                kind: .problem, title: "This PDF is locked",
                text: "It needs a password to open. Save an unlocked copy, or paste the words under Text."
            )
        case .unreadable:
            return Notice(kind: .problem, title: "This PDF could not be opened", text: "The file may be damaged.")
        }
    }

    /// Reads a PDF chosen from the device.
    func choose(pdf url: URL) {
        notice = nil
        run += 1
        let id = run
        let name = url.deletingPathExtension().lastPathComponent
        stage = .reading
        workingSince = Date()
        task = Task { [weak self] in
            let result = await Task.detached { Result { try WritePDF.read(url: url) } }.value
            guard let self, self.run == id else { return }
            self.task = nil
            self.stage = .compose
            self.workingSince = nil
            switch result {
            case .success(let read) where read.text.isEmpty:
                self.file = nil
                self.notice = Notice(
                    kind: .problem, title: "No words found in this PDF",
                    text: "It may be a scan, which holds pictures of its pages and no text."
                )
            case .success(let read):
                self.file = File(name: name, text: read.text, pages: read.pages, title: read.title)
            case .failure(let error):
                self.file = nil
                self.notice = Self.notice(for: error as? WritePDF.Failure ?? .unreadable)
            }
        }
    }

    // MARK: - The words

    private func proceed(
        with text: String, title: String?, on format: PageFormat, paying generate: GenerateSession, run id: Int
    ) {
        let words = ReadableText.tidyLines(text)
        guard !words.isEmpty else {
            settle(Notice(kind: .problem, title: "There are no words to write", text: "Type or paste some first."))
            return
        }
        if summarise {
            summarise(words, title: title, on: format, paying: generate, run: id)
        } else {
            sourceWasCut = false
            show(words, summary: false)
        }
    }

    private func show(_ words: String, summary: Bool) {
        draft = words
        draftIsSummary = summary
        nextSheet = 0
        placedElementID = nil
        task = nil
        thought = nil
        workingSince = nil
        stage = .review
    }

    private func settle(_ problem: Notice?) {
        task = nil
        thought = nil
        workingSince = nil
        notice = problem
        stage = .compose
    }

    // MARK: - Summary

    private func summarise(
        _ words: String, title: String?, on format: PageFormat, paying generate: GenerateSession, run id: Int
    ) {
        let request = WriteRequest(
            source: words, title: title, length: length, form: form,
            wordsPerSheet: WriteLayout.wordsPerSheet(on: format, style: style)
        )
        let wasCut = WritePrompt.clip(words).wasCut
        thought = nil
        workingSince = Date()
        stage = .summarising(characters: 0)
        let transport = generate.requestTransport
        task = Task { [weak self] in
            var stream = ClaudeStream()
            var failure: ClaudeFailure?
            var signedIn = false
            do {
                guard let paid = await generate.credential() else {
                    guard let self, self.run == id else { return }
                    self.settle(Self.needsClaude)
                    return
                }
                signedIn = paid.signedIn
                try Task.checkCancellation()
                var call = URLRequest(url: ClaudeMessages.endpoint)
                call.httpMethod = "POST"
                call.timeoutInterval = 600
                for (name, value) in ClaudeMessages.headers(paid.credential) {
                    call.setValue(value, forHTTPHeaderField: name)
                }
                call.httpBody = try ClaudeMessages.body(
                    system: WritePrompt.system, turns: [ClaudeTurn(role: .user, text: WritePrompt.user(request))]
                )
                let reply = try await transport.open(call)
                guard reply.status == 200 else {
                    var body = Data()
                    for try await line in reply.lines where body.count < 20_000 {
                        body.append(Data(line.utf8))
                    }
                    throw ClaudeFailure(status: reply.status, body: body, redacting: paid.credential.secret)
                }
                var reported = 0
                var thoughtOf = 0
                for try await line in reply.lines {
                    stream.consume(line: line)
                    if let failure = stream.failure { throw failure }
                    let arrived = stream.text.utf8.count
                    if arrived == 0, stream.thinking.utf8.count != thoughtOf {
                        thoughtOf = stream.thinking.utf8.count
                        self?.progress(0, thought: stream.latestThought, run: id)
                    }
                    if arrived - reported >= 80 {
                        reported = arrived
                        self?.progress(arrived, thought: nil, run: id)
                    }
                    if stream.isFinished { break }
                }
                try Task.checkCancellation()
            } catch is CancellationError {
                return
            } catch let known as ClaudeFailure {
                failure = known
            } catch let error as URLError {
                if error.code == .cancelled { return }
                failure = .offline
            } catch {
                failure = .other("Something went wrong while asking for the summary. Try again.")
            }
            guard let self, self.run == id else { return }
            if failure == .badKey {
                self.settle(Self.needsClaude)
            } else if let failure {
                self.settle(Notice(
                    kind: .problem, title: "No summary this time", text: Self.explanation(of: failure, signedIn: signedIn)
                ))
            } else {
                let summary = WriteText.plain(reply: stream.text)
                if summary.isEmpty {
                    self.settle(Notice(kind: .problem, title: "No summary this time", text: "Claude sent back nothing. Try again."))
                } else {
                    self.sourceWasCut = wasCut
                    self.show(summary, summary: true)
                }
            }
        }
    }

    static let needsClaude = Notice(
        kind: .needsClaude, title: "A summary needs Claude",
        text: "Add an Anthropic key or sign in under Generate, then come back. Writing words out as they are needs neither."
    )

    private static func explanation(of failure: ClaudeFailure, signedIn: Bool) -> String {
        switch failure {
        case .refused:
            return "Claude declined to summarise that."
        case .tooLong, .plannedTooLong:
            return "The summary ran too long to finish. Choose a shorter length and try again."
        default:
            return failure.explanation(signedIn: signedIn)
        }
    }

    private func progress(_ characters: Int, thought latest: String?, run id: Int) {
        guard run == id, case .summarising = stage else { return }
        if characters > 0 {
            stage = .summarising(characters: characters)
        } else if let latest {
            thought = latest
        }
    }

    // MARK: - Sheets

    /// The words as the pen will write them, divided over sheets of this paper.
    func laid(on format: PageFormat) -> Laid {
        if let laid, laid.draft == draft, laid.style == style, laid.format == format { return laid.value }
        let plottable = WriteText.plottable(draft, font: style.font)
        let value = Laid(sheets: WriteLayout.sheets(plottable.text, on: format, style: style), dropped: plottable.dropped)
        laid = (draft, style, format, value)
        return value
    }

    /// The sheet to put on the page next, or nil once every sheet has been placed.
    func sheetToPlace(on format: PageFormat) -> (text: String, number: Int, of: Int)? {
        guard stage == .review else { return nil }
        let sheets = laid(on: format).sheets
        guard nextSheet < sheets.count else { return nil }
        return (sheets[nextSheet], nextSheet + 1, sheets.count)
    }

    func placed(_ element: UUID) {
        placedElementID = element
        nextSheet += 1
    }

    // MARK: - Leaving

    /// Stops opening a link or waiting for a summary. What was entered stays.
    func cancel() {
        task?.cancel()
        task = nil
        run += 1
        thought = nil
        workingSince = nil
        if isWorking { stage = .compose }
    }

    /// Back to choosing the source. What was typed or chosen stays; the words made from it go.
    func startOver() {
        cancel()
        notice = nil
        draft = ""
        draftIsSummary = false
        sourceWasCut = false
        nextSheet = 0
        placedElementID = nil
        stage = .compose
    }

    /// Takes up a pasted transcript after a YouTube link.
    func pasteInstead() {
        notice = nil
        source = .text
    }
}

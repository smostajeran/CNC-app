import CNCCore
import Foundation

/// The reply to a Generate request: its HTTP status and its body, line by line.
struct GenerateReply {
    var status: Int
    var lines: AsyncThrowingStream<String, Error>
}

/// Sends a Generate request. The app uses the network; the fixtures and the rehearsal
/// answer from memory.
protocol GenerateTransport {
    func open(_ request: URLRequest) async throws -> GenerateReply
}

/// Talks to Anthropic over HTTPS, keeping no cache and no cookies.
struct NetworkTransport: GenerateTransport {
    private static let session = URLSession(configuration: .ephemeral)

    func open(_ request: URLRequest) async throws -> GenerateReply {
        let (bytes, response) = try await Self.session.bytes(for: request)
        let lines = AsyncThrowingStream<String, Error> { continuation in
            let reader = Task {
                do {
                    for try await line in bytes.lines {
                        continuation.yield(line)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in reader.cancel() }
        }
        return GenerateReply(status: (response as? HTTPURLResponse)?.statusCode ?? 0, lines: lines)
    }
}

/// One Generate conversation: an idea, the drawing Claude made of it, and any changes
/// asked for since. It holds the drawing until it is placed on the page.
/// Penlift's own AI, reached through the customer's Penlift account. No Claude key is
/// needed: the account service holds one and keeps each account to an allowance.
@MainActor
protocol PenliftAISource: AnyObject {
    /// Signed in to an account whose service is set up.
    var canAskPenliftAI: Bool { get }
    func penliftAICall(kind: AIKind, turns: [ClaudeTurn]) async throws -> AccountHTTPRequest
    /// A request was answered or refused: what is left of the allowance has changed.
    func penliftAIAnswered()
}

/// A request ready to send, and how it is paid for.
struct PreparedAICall {
    var request: URLRequest
    /// Kept out of any message shown.
    var secret: String
    /// Paid by a Claude Console sign-in.
    var signedIn: Bool
    /// Asked through the Penlift account.
    var viaPenlift: Bool

    func failure(status: Int, body: Data) -> ClaudeFailure {
        viaPenlift
            ? AIRefusal.failure(status: status, body: body)
            : ClaudeFailure(status: status, body: body, redacting: secret)
    }
}

@MainActor
final class GenerateSession: ObservableObject {
    /// Used when no key is saved and no Claude sign-in is chosen.
    weak var penlift: PenliftAISource?

    enum State: Equatable {
        /// Nothing to pay for a drawing with yet: no sign-in and no stored key.
        case needsKey
        case idle
        /// Waiting for the reply; `characters` of the drawing have arrived so far.
        case working(characters: Int)
        case result(GeneratedDesign)
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    /// A problem that left the earlier drawing, or the key form, in place.
    @Published private(set) var notice: String?
    @Published var idea = ""
    @Published var style: GenerateStyle = .blueprint
    /// The change asked of the drawing on show.
    @Published var change = ""

    /// Drawings are paid for with a Claude sign-in, not a stored key.
    @Published private(set) var usesAccount = false
    /// Waiting for the sign-in to be approved in the browser.
    @Published private(set) var isSigningIn = false
    /// Whether the sign-in tool is on this device; nil until it has been looked for.
    @Published private(set) var hasSignInTool: Bool?

    /// What the drawing on show was made for.
    private(set) var request: GenerateRequest?
    /// The pen layers of that request, in its pen order.
    private(set) var layerIDs: [UUID] = []

    /// The drawing as far as it has arrived, while a reply is still coming in.
    @Published private(set) var sketch: GeneratedDesign?
    /// The latest line of Claude's thinking while a drawing is awaited, if any has arrived.
    @Published private(set) var thought: String?
    /// When the drawing now awaited was asked for; nil when none is.
    @Published private(set) var workingSince: Date?

    /// What to go back to if the request in flight gives no drawing.
    private struct Pending {
        var shown: GeneratedDesign?
        var turns: [ClaudeTurn]
    }

    private var store: GenerateKeyStore
    private var transport: GenerateTransport
    private var account: ClaudeAccount?
    /// Remembers the choice of sign-in over key. Nil keeps it for this run only.
    private var defaults: UserDefaults?
    private static let accountChoice = "generate.usesClaudeAccount"
    private var turns: [ClaudeTurn] = []
    private var task: Task<Void, Never>?
    private var pending: Pending?
    /// Counts requests, so a reply to one that was cancelled or replaced is ignored.
    private var run = 0

    init(
        store: GenerateKeyStore = KeychainKeyStore(),
        transport: GenerateTransport = NetworkTransport(),
        account: ClaudeAccount? = ClaudeAccounts.device,
        defaults: UserDefaults? = .standard
    ) {
        self.store = store
        self.transport = transport
        self.account = account
        self.defaults = defaults
        usesAccount = account != nil && defaults?.bool(forKey: Self.accountChoice) == true
    }

    /// Swaps where the key is kept, how requests are sent and what sign-in there is,
    /// and forgets the choice between them. For fixtures and rehearsals.
    func use(store: GenerateKeyStore, transport: GenerateTransport, account: ClaudeAccount? = nil) {
        cancel()
        self.store = store
        self.transport = transport
        self.account = account
        defaults = nil
        usesAccount = false
        isSigningIn = false
        hasSignInTool = nil
        if state != .needsKey { state = .idle }
        checkKey()
    }

    /// Whether this device can sign in at all.
    var canSignIn: Bool { account != nil }

    /// Shows a state without sending anything. For the fixtures.
    func stage(
        _ state: State, sketch: GeneratedDesign? = nil, thought: String? = nil, since: Date? = nil,
        on page: PageDocument
    ) {
        let made = DesignStudio.generateRequest(idea: idea, style: style, on: page)
        request = made.request
        layerIDs = made.layerIDs
        self.sketch = sketch
        self.thought = thought
        workingSince = since
        self.state = state
    }

    var isWorking: Bool {
        if case .working = state { return true }
        return false
    }

    var design: GeneratedDesign? {
        if case .result(let design) = state { return design }
        return nil
    }

    /// The drawing to show on the paper: the finished one, or while a reply comes in,
    /// what has arrived of it, or the drawing being replaced until then.
    var preview: GeneratedDesign? {
        design ?? sketch ?? pending?.shown
    }

    /// The name the placed drawing goes by on the page.
    var placedName: String {
        let words = (request?.idea ?? idea).trimmingCharacters(in: .whitespacesAndNewlines)
        let name = "\((request?.style ?? style).title): \(words)"
        return name.count > 40 ? String(name.prefix(39)) + "…" : name
    }

    var canGenerate: Bool {
        !isWorking && state != .needsKey && !idea.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var canRefine: Bool {
        design != nil && !change.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Key

    /// Looks for a way to pay: the sign-in if that was chosen, else a stored key.
    /// Called when the panel opens, so the keychain is not touched until Generate is
    /// used, and not at all with a sign-in.
    func checkKey() {
        let ready = usesAccount || store.read() != nil || usesPenlift
        if !ready, !isWorking {
            state = .needsKey
            lookForSignInTool()
        } else if ready, state == .needsKey {
            state = .idle
        }
    }

    // MARK: - Paying for other requests

    /// How requests are sent, so Write shares this connection and its stand-ins.
    var requestTransport: GenerateTransport { transport }

    /// Requests go through the Penlift account: there is no key and no Claude sign-in,
    /// and the customer is signed in to Penlift.
    var usesPenlift: Bool {
        !usesAccount && store.read() == nil && penlift?.canAskPenliftAI == true
    }

    /// The request for these turns, paid for by whichever way is set up: the Claude
    /// sign-in if chosen, else the saved key, else the Penlift account. Nil when none is.
    func prepare(kind: AIKind, turns: [ClaudeTurn]) async throws -> PreparedAICall? {
        var call = URLRequest(url: ClaudeMessages.endpoint)
        call.httpMethod = "POST"
        // Quiet stretches while the model thinks are long; the stream's pings break them up.
        call.timeoutInterval = 600
        let credential: ClaudeCredential
        if usesAccount {
            // A sign-in that has run out or gone is treated like a rejected key.
            guard let token = try? await account?.token() else { throw ClaudeFailure.badKey }
            credential = .accessToken(token)
        } else if let key = store.read() {
            credential = .apiKey(key)
        } else if let penlift, penlift.canAskPenliftAI {
            let asked: AccountHTTPRequest
            do {
                asked = try await penlift.penliftAICall(kind: kind, turns: turns)
            } catch AccountError.offline {
                throw ClaudeFailure.offline
            } catch {
                throw ClaudeFailure.other("Your Penlift sign-in has ended. Sign in again to use Penlift's AI.")
            }
            call.url = asked.url
            call.httpMethod = asked.method
            for (name, value) in asked.headers { call.setValue(value, forHTTPHeaderField: name) }
            call.httpBody = asked.body
            let bearer = asked.headers["Authorization"].map { String($0.dropFirst("Bearer ".count)) } ?? ""
            return PreparedAICall(request: call, secret: bearer, signedIn: false, viaPenlift: true)
        } else {
            return nil
        }
        for (name, value) in ClaudeMessages.headers(credential) {
            call.setValue(value, forHTTPHeaderField: name)
        }
        call.httpBody = try ClaudeMessages.body(system: kind.system, turns: turns)
        return PreparedAICall(request: call, secret: credential.secret, signedIn: usesAccount, viaPenlift: false)
    }

    /// Finds out whether the sign-in tool is installed, to offer the button or the
    /// way to install it.
    func lookForSignInTool() {
        guard let account else { return }
        Task { [weak self] in
            let found = await account.hasTool()
            self?.hasSignInTool = found
        }
    }

    // MARK: - Sign-in

    /// Opens the browser to sign in to the Claude Console.
    func signIn() {
        guard let account, !isSigningIn else { return }
        isSigningIn = true
        notice = nil
        Task { [weak self] in
            var problem: String?
            var stopped = false
            do {
                try await account.signIn()
                // The sign-in counts once it can pay for a request.
                _ = try await account.token()
            } catch ClaudeAccountError.cancelled {
                stopped = true
            } catch ClaudeAccountError.noTool {
                problem = "Anthropic’s sign-in tool was not found on this Mac. Install it, then check again."
            } catch {
                problem = "The sign-in did not finish. Try again, and approve it in the browser tab that opens."
            }
            guard let self else { return }
            self.isSigningIn = false
            if stopped { return }
            if let problem {
                self.notice = problem
                self.lookForSignInTool()
                return
            }
            self.setUsesAccount(true)
            self.notice = nil
            if self.state == .needsKey { self.state = .idle }
        }
    }

    func cancelSignIn() {
        account?.cancelSignIn()
    }

    /// Goes back to paying with a key. The sign-in itself is left alone: other tools
    /// on this device may be using it.
    func leaveAccount() {
        cancel()
        setUsesAccount(false)
        turns = []
        request = nil
        notice = nil
        if state != .needsKey { state = .idle }
        checkKey()
    }

    private func setUsesAccount(_ uses: Bool) {
        usesAccount = uses
        defaults?.set(uses, forKey: Self.accountChoice)
    }

    func saveKey(_ key: String) {
        let cleaned = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        guard !cleaned.contains(where: \.isWhitespace) else {
            notice = "That does not look like an API key. Paste it again without spaces or line breaks."
            return
        }
        guard store.save(cleaned) else {
            notice = "The key could not be saved in the keychain."
            return
        }
        // Saving a key is choosing the key.
        setUsesAccount(false)
        notice = nil
        state = .idle
    }

    func removeKey() {
        cancel()
        store.remove()
        turns = []
        request = nil
        notice = nil
        state = .needsKey
    }

    // MARK: - Asking

    /// Draws the idea for this page's paper and pens.
    func generate(on page: PageDocument) {
        let wanted = idea.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty, !isWorking else { return }
        let made = DesignStudio.generateRequest(idea: wanted, style: style, on: page)
        request = made.request
        layerIDs = made.layerIDs
        turns = [ClaudeTurn(role: .user, text: GeneratePrompt.user(made.request))]
        send(restoring: nil, turns: [])
    }

    /// Asks for the change in `change` to the drawing on show.
    func refine() {
        let wanted = change.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let design, !wanted.isEmpty else { return }
        let before = turns
        turns.append(ClaudeTurn(role: .user, text: GeneratePrompt.refine(wanted)))
        send(restoring: design, turns: before)
    }

    /// Draws the same idea again from the start.
    func regenerate() {
        guard let first = turns.first, !isWorking else { return }
        let before = turns
        let shown = design
        turns = [first]
        send(restoring: shown, turns: before)
    }

    /// Stops the request in flight and goes back to what was there before it.
    func cancel() {
        guard let pending else { return }
        task?.cancel()
        task = nil
        run += 1
        settle(nil, restoring: pending.shown, turns: pending.turns)
    }

    /// The drawing has been put on the page; the next idea starts afresh.
    func placed() {
        startOver()
    }

    /// Back to the idea, keeping its words, to ask for something else.
    func startOver() {
        cancel()
        turns = []
        change = ""
        notice = nil
        if state != .needsKey { state = .idle }
    }

    private func send(restoring shown: GeneratedDesign?, turns before: [ClaudeTurn]) {
        let signedIn = usesAccount
        guard signedIn || store.read() != nil || usesPenlift else {
            turns = before
            state = .needsKey
            return
        }
        guard let request else { return }
        task?.cancel()
        run += 1
        let id = run
        pending = Pending(shown: shown, turns: before)
        notice = nil
        sketch = nil
        thought = nil
        workingSince = Date()
        state = .working(characters: 0)
        let asked = turns
        let transport = self.transport
        task = Task { [weak self] in
            var stream = ClaudeStream()
            var failure: ClaudeFailure?
            var cancelled = false
            do {
                guard let prepared = try await self?.prepare(kind: .drawing, turns: asked) else {
                    throw ClaudeFailure.badKey
                }
                try Task.checkCancellation()
                defer { if prepared.viaPenlift { self?.penlift?.penliftAIAnswered() } }
                let reply = try await transport.open(prepared.request)
                guard reply.status == 200 else {
                    var body = Data()
                    for try await line in reply.lines where body.count < 20_000 {
                        body.append(Data(line.utf8))
                    }
                    throw prepared.failure(status: reply.status, body: body)
                }
                var reported = 0
                var sketched = 0
                var thoughtOf = 0
                for try await line in reply.lines {
                    stream.consume(line: line)
                    if let failure = stream.failure { throw failure }
                    let arrived = stream.text.utf8.count
                    // Until the drawing starts, show what Claude is thinking about.
                    if arrived == 0, stream.thinking.utf8.count != thoughtOf {
                        thoughtOf = stream.thinking.utf8.count
                        self?.think(stream.latestThought, run: id)
                    }
                    if arrived - reported >= 200 {
                        reported = arrived
                        // Every so often, show the lines that have arrived so far.
                        let draw = arrived - sketched >= Self.sketchEvery
                        if draw { sketched = arrived }
                        self?.progress(arrived, sketching: draw ? stream.text : nil, request: request, run: id)
                    }
                    if stream.isFinished { break }
                }
                try Task.checkCancellation()
            } catch is CancellationError {
                cancelled = true
            } catch let known as ClaudeFailure {
                failure = known
            } catch let error as URLError {
                if error.code == .cancelled { cancelled = true } else { failure = .offline }
            } catch {
                failure = .other("Something went wrong while asking for the drawing. Try again.")
            }
            guard let self, self.run == id else { return }
            if cancelled {
                self.settle(nil, restoring: shown, turns: before)
            } else if let failure {
                self.settle(failure, restoring: shown, turns: before, signedIn: signedIn)
            } else {
                self.finish(stream, request: request, restoring: shown, turns: before)
            }
        }
    }

    /// Characters of reply between redraws of the drawing in progress.
    private static let sketchEvery = 1500

    private func think(_ latest: String?, run id: Int) {
        guard run == id, isWorking, thought != latest else { return }
        thought = latest
    }

    private func progress(_ characters: Int, sketching text: String?, request: GenerateRequest, run id: Int) {
        guard run == id, isWorking else { return }
        state = .working(characters: characters)
        if let text, let partial = try? GeneratedDesign.parse(reply: text, request: request, complete: false) {
            sketch = partial
        }
    }

    private func finish(
        _ stream: ClaudeStream,
        request: GenerateRequest,
        restoring shown: GeneratedDesign?,
        turns before: [ClaudeTurn]
    ) {
        do {
            let design = try GeneratedDesign.parse(reply: stream.text, request: request, complete: stream.isComplete)
            turns.append(ClaudeTurn(role: .assistant, text: stream.text))
            change = ""
            pending = nil
            sketch = nil
            task = nil
            thought = nil
            workingSince = nil
            state = .result(design)
        } catch {
            let ranOut = stream.stopReason == "max_tokens"
            let failure: ClaudeFailure = ranOut
                ? (stream.text.isEmpty ? .plannedTooLong : .tooLong)
                : .other((error as? GenerateError)?.localizedDescription ?? "The reply could not be read as a drawing. Try again.")
            settle(failure, restoring: shown, turns: before)
        }
    }

    /// Ends a request that gave no new drawing. With an earlier drawing on show, that
    /// drawing and its conversation come back; `failure` nil is a quiet cancel.
    private func settle(
        _ failure: ClaudeFailure?,
        restoring shown: GeneratedDesign?,
        turns before: [ClaudeTurn],
        signedIn: Bool = false
    ) {
        let message = failure?.explanation(signedIn: signedIn)
        pending = nil
        sketch = nil
        task = nil
        thought = nil
        workingSince = nil
        turns = before
        if failure == .badKey {
            // The sign-in no longer pays for drawings; offer both ways in again.
            if signedIn { setUsesAccount(false) }
            notice = message
            state = .needsKey
            lookForSignInTool()
        } else if let shown {
            notice = message
            state = .result(shown)
        } else if let message {
            state = .failed(message)
        } else {
            state = .idle
        }
    }
}

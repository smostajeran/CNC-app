import CNCCore
import Foundation

/// Answers Generate requests from a script instead of the network, and keeps what was
/// asked. The fixtures and the rehearsal use it; nothing here leaves the device.
@MainActor
final class ScriptedTransport: GenerateTransport {
    enum Reply {
        /// A streamed drawing, ending with this stop reason.
        case drawing(String, stop: String = "end_turn")
        /// An HTTP error with an API error type.
        case error(status: Int, type: String)
        /// A reply that starts and then never ends, as a slow one looks until cancelled.
        case hold
    }

    var replies: [Reply]
    private(set) var requests: [URLRequest] = []

    init(_ replies: [Reply] = []) {
        self.replies = replies
    }

    func open(_ request: URLRequest) async throws -> GenerateReply {
        requests.append(request)
        let reply = replies.isEmpty ? Reply.hold : replies.removeFirst()
        switch reply {
        case .drawing(let text, let stop):
            return GenerateReply(status: 200, lines: Self.stream(Self.events(text, stop: stop), finishes: true))
        case .error(let status, let type):
            let body = #"{"type":"error","error":{"type":"\#(type)","message":"Scripted \#(type)."}}"#
            return GenerateReply(status: status, lines: Self.stream([body], finishes: true))
        case .hold:
            return GenerateReply(
                status: 200,
                lines: Self.stream([
                    #"data: {"type":"message_start","message":{"id":"msg_script"}}"#,
                    #"data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"**Laying out the page**\n\nThe lens goes in the middle."}}"#,
                ], finishes: false)
            )
        }
    }

    private static func stream(_ lines: [String], finishes: Bool) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            lines.forEach { continuation.yield($0) }
            if finishes { continuation.finish() }
        }
    }

    /// The reply as the API streams it: the text in pieces, then why it stopped.
    static func events(_ text: String, stop: String) -> [String] {
        func event(_ object: [String: Any]) -> String {
            let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
            return "data: " + String(decoding: data, as: UTF8.self)
        }
        var lines = [event(["type": "message_start", "message": ["id": "msg_script"]])]
        var rest = Substring(text)
        while !rest.isEmpty {
            let piece = rest.prefix(240)
            rest = rest.dropFirst(piece.count)
            lines.append(event([
                "type": "content_block_delta",
                "index": 0,
                "delta": ["type": "text_delta", "text": String(piece)],
            ]))
        }
        lines.append(event(["type": "message_delta", "delta": ["stop_reason": stop]]))
        lines.append(event(["type": "message_stop"]))
        return lines
    }
}

/// A Claude sign-in that behaves as scripted, for the fixtures and the rehearsal.
@MainActor
final class ScriptedAccount: ClaudeAccount {
    static let token = "scripted-sign-in-token-not-real"

    var installed: Bool
    var signedIn: Bool
    /// What pressing Sign in leads to.
    var outcome: Result<Void, ClaudeAccountError> = .success(())
    /// Holds a sign-in open, as while the browser waits for an approval.
    var waits = false
    private(set) var tokensGiven = 0
    private var waiting: CheckedContinuation<Void, Never>?

    init(installed: Bool = true, signedIn: Bool = false) {
        self.installed = installed
        self.signedIn = signedIn
    }

    func hasTool() async -> Bool { installed }

    func token() async throws -> String {
        guard installed else { throw ClaudeAccountError.noTool }
        guard signedIn else { throw ClaudeAccountError.signedOut }
        tokensGiven += 1
        return Self.token
    }

    func signIn() async throws {
        guard installed else { throw ClaudeAccountError.noTool }
        if waits {
            await withCheckedContinuation { waiting = $0 }
            throw ClaudeAccountError.cancelled
        }
        try outcome.get()
        signedIn = true
    }

    nonisolated func cancelSignIn() {
        Task { @MainActor in
            waiting?.resume()
            waiting = nil
        }
    }
}

/// A reply of the kind Generate asks for: a small blueprint of a film camera for two
/// pens, written by hand. It stands in for Claude in the fixtures and the rehearsal.
enum GenerateSample {
    static let idea = "A vintage 35 mm film camera, front and side views"

    static let reply: String = {
        func line(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) -> String {
            #"<line x1="\#(x1)" y1="\#(y1)" x2="\#(x2)" y2="\#(y2)"/>"#
        }
        func rect(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> String {
            #"<rect x="\#(x)" y="\#(y)" width="\#(width)" height="\#(height)"/>"#
        }
        func circle(_ x: Double, _ y: Double, _ radius: Double) -> String {
            #"<circle cx="\#(x)" cy="\#(y)" r="\#(radius)"/>"#
        }
        func text(_ x: Double, _ y: Double, _ size: Double, _ words: String, anchor: String = "start") -> String {
            #"<text x="\#(x)" y="\#(y)" font-size="\#(size)" text-anchor="\#(anchor)">\#(words)</text>"#
        }
        /// A dimension line with open arrowheads and its extension lines.
        func widthDimension(_ x1: Double, _ x2: Double, y: Double, from edge: Double, _ label: String) -> [String] {
            [
                line(x1, edge + 2, x1, y + 4), line(x2, edge + 2, x2, y + 4), line(x1, y, x2, y),
                line(x1, y, x1 + 3, y - 1.2), line(x1, y, x1 + 3, y + 1.2),
                line(x2, y, x2 - 3, y - 1.2), line(x2, y, x2 - 3, y + 1.2),
                text((x1 + x2) / 2, y - 1.5, 3.5, label, anchor: "middle"),
            ]
        }

        var outline: [String] = [
            rect(3, 3, 281, 184),
            // Front view.
            rect(40, 50, 110, 70), rect(45, 42, 100, 8), rect(82, 34, 26, 8),
            rect(128, 37, 10, 5), rect(52, 36, 12, 6),
            circle(95, 88, 28), circle(95, 88, 22),
            rect(118, 56, 16, 10),
            // Side view.
            rect(200, 50, 32, 70), rect(206, 34, 20, 16), rect(232, 66, 26, 44), rect(258, 62, 6, 52),
            // Title block.
            rect(186, 158, 98, 29),
            text(190, 167, 5, "35 MM FILM CAMERA"),
        ]
        outline.append(#"<path d="M 40 58 Q 34 58 34 64 L 34 106 Q 34 112 40 112"/>"#)

        var fine: [String] = [
            circle(95, 88, 14), circle(95, 88, 6), circle(60, 62, 4),
            line(186, 171, 284, 171), line(186, 179, 284, 179), line(236, 171, 236, 187),
            text(190, 177, 3, "SCALE 1:1"), text(240, 177, 3, "SHEET 1 OF 1"),
            text(190, 185, 3, "DRAWN: PENLIFT"), text(240, 185, 3, "DWG NO. 001"),
            text(95, 148, 4, "FRONT VIEW", anchor: "middle"), text(232, 148, 4, "SIDE VIEW", anchor: "middle"),
            // Leader to the lens.
            line(115, 68, 140, 24), line(140, 24, 160, 24), text(162, 25.2, 3.5, "LENS DIA 56"),
            line(115, 68, 114.4, 64.8), line(115, 68, 117.6, 66),
            #"<g transform="rotate(-90 26 85)">"# + text(26, 85, 3.5, "70", anchor: "middle") + "</g>",
            line(30, 50, 30, 120), line(26, 50, 38, 50), line(26, 120, 38, 120),
            line(30, 50, 28.8, 53), line(30, 50, 31.2, 53), line(30, 120, 28.8, 117), line(30, 120, 31.2, 117),
        ]
        fine += widthDimension(40, 150, y: 132, from: 120, "110")
        fine += widthDimension(200, 264, y: 132, from: 120, "64")
        // Grip texture on the body, and section hatching on the lens front.
        for step in 0..<9 {
            let x = 44 + Double(step) * 2
            fine.append(line(x, 72, x, 114))
        }
        for step in 0..<12 {
            let y = 66 + Double(step) * 4
            fine.append(line(258, y, 264, y - 4))
        }
        let centres = [line(22, 88, 276, 88), line(95, 26, 95, 126), line(216, 26, 216, 126)]

        return """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 287 190" fill="none">
        <g id="pen-1">
        \(fine.joined(separator: "\n"))
        <g stroke-dasharray="8 2 1.5 2">
        \(centres.joined(separator: "\n"))
        </g>
        </g>
        <g id="pen-2">
        \(outline.joined(separator: "\n"))
        </g>
        </svg>
        """
    }()

    /// The reply as far as it has come part-way through.
    static func partial(_ share: Double) -> String {
        String(reply.prefix(Int(Double(reply.count) * share)))
    }
}

/// Drives the Generate session the way the panel does, against scripted replies, and
/// reports every step that did not do what it should. The snapshot renderer runs it.
/// No request leaves the device and no real key is read or stored.
@MainActor
enum GenerateRehearsal {
    static let key = "sk-ant-rehearsal-not-a-real-key"

    static func run(on model: AppModel) async -> [String] {
        var failures: [String] = []
        func expect(_ passed: Bool, _ step: String) {
            if !passed { failures.append(step) }
        }

        let session = model.generate
        let transport = ScriptedTransport()
        session.use(store: MemoryKeyStore(), transport: transport)
        func settle() async {
            for _ in 0..<600 where session.isWorking {
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
        }
        func body(_ request: URLRequest?) -> [String: Any] {
            guard let data = request?.httpBody,
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
            return object
        }

        // The key.
        expect(session.state == .needsKey, "without a key the panel does not ask for one")
        session.saveKey("sk ant with spaces")
        expect(session.state == .needsKey && session.notice != nil, "a key with spaces was accepted")
        session.idea = GenerateSample.idea
        session.generate(on: model.page)
        expect(transport.requests.isEmpty, "a request was sent without a key")
        session.saveKey("  \(key)\n")
        expect(session.state == .idle && session.notice == nil, "a pasted key was not saved")

        // A first drawing.
        transport.replies = [.drawing(GenerateSample.reply)]
        session.style = .blueprint
        session.generate(on: model.page)
        expect(session.isWorking, "Generate did not start working")
        await settle()
        guard let first = session.design else {
            return failures + ["no drawing came back from a good reply: \(session.state)"]
        }
        expect(first.isComplete, "a finished reply was shown as cut short")
        expect(first.pensUsed == 2, "the drawing was not split across the two pens")
        expect(first.strokeCount > 40, "the drawing lost most of its strokes")
        let sent = transport.requests.first
        expect(sent?.url?.host == "api.anthropic.com", "the request did not go to Anthropic")
        expect(sent?.value(forHTTPHeaderField: "x-api-key") == key, "the request did not carry the trimmed key")
        expect(body(sent)["model"] as? String == ClaudeMessages.model, "the request named another model")
        let asked = ((body(sent)["messages"] as? [[String: Any]])?.first?["content"] as? String) ?? ""
        expect(asked.contains("pen-2") && asked.contains(GenerateSample.idea), "the request left out the pens or the idea")
        expect(!asked.contains(key), "the key was put in the prompt")

        // A change that fails keeps the drawing.
        transport.replies = [.error(status: 529, type: "overloaded_error")]
        session.change = "add a neck strap"
        session.refine()
        await settle()
        expect(session.design == first, "a failed change lost the drawing")
        expect(session.notice?.contains("busy") == true, "a busy reply was not explained")
        expect(session.change == "add a neck strap", "a failed change cleared what was asked")

        // A change that works replaces it, and was asked with the conversation so far.
        let revised = GenerateSample.reply.replacingOccurrences(
            of: "</g>\n</svg>", with: #"<path d="M 40 50 Q 20 20 60 30"/></g></svg>"#
        )
        transport.replies = [.drawing(revised)]
        session.refine()
        await settle()
        expect(session.design?.strokeCount == first.strokeCount + 1, "the change did not replace the drawing")
        expect(session.change.isEmpty && session.notice == nil, "the change box was not cleared after it worked")
        let roles = (body(transport.requests.last)["messages"] as? [[String: Any]])?.compactMap { $0["role"] as? String }
        expect(roles == ["user", "assistant", "user"], "the change was asked without the drawing it changes")

        // Cancelling a redraw goes back to the drawing at once.
        let second = session.design
        transport.replies = [.hold]
        session.regenerate()
        expect(session.isWorking && session.preview == second, "the old drawing left the paper before a new one arrived")
        expect(session.workingSince != nil, "the wait has no start to count from")
        try? await Task.sleep(nanoseconds: 60_000_000)
        expect(session.thought == "The lens goes in the middle.", "the thinking was not shown while waiting: \(session.thought ?? "nothing")")
        let asksForThinking = (body(transport.requests.last)["thinking"] as? [String: String])?["display"] == "summarized"
        expect(asksForThinking, "the request did not ask for the thinking summary")
        session.cancel()
        expect(session.design == second && session.notice == nil, "Cancel did not bring the drawing back")
        expect(session.thought == nil && session.workingSince == nil, "the wait was still shown after Cancel")
        try? await Task.sleep(nanoseconds: 30_000_000)
        expect(session.design == second, "a cancelled request changed the drawing afterwards")

        // A reply that ran out while still planning says so, and the drawing stays.
        let kept = session.design
        transport.replies = [.drawing("", stop: "max_tokens")]
        session.regenerate()
        await settle()
        expect(session.design == kept, "running out while planning lost the drawing")
        expect(session.notice?.contains("planning") == true, "running out while planning was not explained: \(session.notice ?? "nothing")")

        // A reply cut off part-way is shown as far as it got.
        transport.replies = [.drawing(GenerateSample.partial(0.6), stop: "max_tokens")]
        session.regenerate()
        await settle()
        expect(session.design?.isComplete == false, "a cut-off drawing was shown as finished")
        expect((session.design?.strokeCount ?? 0) > 10, "a cut-off drawing kept none of its strokes")

        // Placing: one item for each pen, on its layer, inside the paper, one step to undo.
        transport.replies = [.drawing(GenerateSample.reply)]
        session.regenerate()
        await settle()
        let before = model.page.elements.count
        let pens = model.page.penLayers.map(\.id)
        model.studioPlaceGenerated()
        let added = Array(model.page.elements.dropFirst(before))
        expect(added.count == 2, "placing made \(added.count) items for two pens")
        expect(added.map(\.layerID) == pens, "the items are not on their own pens")
        expect(model.artworkFit == .fits, "the placed drawing does not fit the paper: \(model.artworkFit)")
        expect(session.state == .idle && session.preview == nil, "the preview stayed on the paper after placing")
        expect(model.selectedElementID == added.first?.id, "the placed drawing is not selected")
        model.undoDocument()
        expect(model.page.elements.count == before, "one Undo did not take the whole drawing off")
        model.redoDocument()
        expect(model.page.elements.count == before + 2, "Redo did not put the drawing back")

        // Replies that give no drawing.
        transport.replies = [.drawing("I can't draw that, sorry.")]
        session.generate(on: model.page)
        await settle()
        if case .failed(let message) = session.state {
            expect(message.contains("no drawing"), "a reply with no drawing was not explained")
        } else {
            expect(false, "a reply with no drawing did not fail")
        }
        transport.replies = [.drawing("", stop: "refusal")]
        session.generate(on: model.page)
        await settle()
        if case .failed(let message) = session.state {
            expect(message.contains("declined"), "a refusal was not explained")
        } else {
            expect(false, "a refusal did not fail")
        }
        transport.replies = [.error(status: 402, type: "billing_error")]
        session.generate(on: model.page)
        await settle()
        if case .failed(let message) = session.state {
            expect(message.contains("credit"), "an account with no credit was not explained")
        } else {
            expect(false, "an account with no credit did not fail")
        }

        // A key Anthropic rejects goes back to the key form, and no message repeats the key.
        transport.replies = [.error(status: 401, type: "authentication_error")]
        session.generate(on: model.page)
        await settle()
        expect(session.state == .needsKey && session.notice != nil, "a rejected key did not ask for the key again")
        expect(session.notice?.contains(key) != true, "a message repeated the key")

        session.removeKey()
        expect(session.state == .needsKey, "Remove key left the panel usable")
        session.generate(on: model.page)
        expect(transport.requests.count == 11, "a request was sent after the key was removed (\(transport.requests.count))")

        failures += await signIn(on: model)
        return failures
    }

    /// Paying with a Claude sign-in instead of a key.
    private static func signIn(on model: AppModel) async -> [String] {
        var failures: [String] = []
        func expect(_ passed: Bool, _ step: String) {
            if !passed { failures.append(step) }
        }
        let session = model.generate
        func settle() async {
            for _ in 0..<600 where session.isWorking || session.isSigningIn || session.hasSignInTool == nil {
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
        }

        // Where the tool is missing, the panel says so and a key still works.
        let missing = ScriptedAccount(installed: false)
        let transport = ScriptedTransport()
        let store = MemoryKeyStore()
        session.use(store: store, transport: transport, account: missing)
        await settle()
        expect(session.state == .needsKey && session.hasSignInTool == false, "a missing sign-in tool was not noticed")
        session.signIn()
        await settle()
        expect(session.state == .needsKey && !session.usesAccount && session.notice != nil,
               "signing in without the tool did not explain itself")

        // A sign-in that is cancelled, and one that does not finish.
        let account = ScriptedAccount()
        session.use(store: store, transport: transport, account: account)
        await settle()
        expect(session.canSignIn && session.hasSignInTool == true, "the sign-in was not offered")
        account.waits = true
        session.signIn()
        try? await Task.sleep(nanoseconds: 20_000_000)
        expect(session.isSigningIn, "the panel did not wait for the browser")
        session.cancelSignIn()
        await settle()
        expect(!session.isSigningIn && session.state == .needsKey && session.notice == nil,
               "cancelling the sign-in left a message or a wait behind")
        account.waits = false
        account.outcome = .failure(.failed)
        session.signIn()
        await settle()
        expect(session.state == .needsKey && !session.usesAccount && session.notice != nil,
               "a sign-in that did not finish was taken as done")

        // Signed in: a drawing is paid for with the sign-in's token and no key.
        account.outcome = .success(())
        session.signIn()
        await settle()
        expect(session.state == .idle && session.usesAccount && session.notice == nil, "signing in did not open Generate")
        transport.replies = [.drawing(GenerateSample.reply)]
        session.idea = GenerateSample.idea
        session.generate(on: model.page)
        await settle()
        expect(session.design != nil, "no drawing came back with a sign-in: \(session.state)")
        let sent = transport.requests.last
        expect(sent?.value(forHTTPHeaderField: "Authorization") == "Bearer \(ScriptedAccount.token)",
               "the request did not carry the sign-in's token")
        expect(sent?.value(forHTTPHeaderField: "x-api-key") == nil, "a key header was sent with a sign-in")
        expect(store.read() == nil, "signing in stored something as a key")
        let body = sent?.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
        expect(!body.contains(ScriptedAccount.token), "the token was put in the request body")

        // Anthropic rejecting the sign-in asks to connect again, without talk of a key.
        session.startOver()
        transport.replies = [.error(status: 401, type: "authentication_error")]
        session.generate(on: model.page)
        await settle()
        expect(session.state == .needsKey && !session.usesAccount, "a rejected sign-in was kept")
        expect(session.notice?.contains("Sign in again") == true && session.notice?.lowercased().contains("key") == false,
               "a rejected sign-in was explained as a key problem")

        // A sign-in that has run out is caught before anything is sent.
        session.signIn()
        await settle()
        account.signedIn = false
        let before = transport.requests.count
        session.generate(on: model.page)
        await settle()
        expect(transport.requests.count == before, "a request was sent with no token")
        expect(session.state == .needsKey && session.notice?.contains("Sign in again") == true,
               "a sign-in that ran out did not ask to sign in again")

        // Going back to a key leaves the sign-in alone and uses the key.
        account.signedIn = true
        session.signIn()
        await settle()
        session.leaveAccount()
        expect(session.state == .needsKey && !session.usesAccount, "Use a key instead kept the sign-in")
        session.saveKey(key)
        transport.replies = [.drawing(GenerateSample.reply)]
        session.generate(on: model.page)
        await settle()
        expect(transport.requests.last?.value(forHTTPHeaderField: "x-api-key") == key, "the key was not used after leaving the sign-in")
        expect(transport.requests.last?.value(forHTTPHeaderField: "Authorization") == nil, "a token was sent alongside the key")
        session.startOver()
        session.removeKey()
        return failures
    }
}

import CNCCore
import Foundation

/// Sends the app's AI requests to an account service held in memory, in place of the network.
struct PenliftServerTransport: GenerateTransport {
    let server: AccountHTTPTransport
    private let log = Log()

    final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: [URLRequest] = []
        func add(_ request: URLRequest) { lock.withLock { kept.append(request) } }
        var all: [URLRequest] { lock.withLock { kept } }
    }

    var requests: [URLRequest] { log.all }

    func open(_ request: URLRequest) async throws -> GenerateReply {
        log.add(request)
        guard let url = request.url else { throw URLError(.badURL) }
        let answer = try await server.send(AccountHTTPRequest(
            method: request.httpMethod ?? "GET", url: url,
            headers: request.allHTTPHeaderFields ?? [:], body: request.httpBody
        ))
        let lines = String(decoding: answer.body, as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        return GenerateReply(status: answer.status, lines: AsyncThrowingStream { continuation in
            for line in lines { continuation.yield(line) }
            continuation.finish()
        })
    }
}

/// A stand-in for Claude behind a demonstration service: it answers every request with
/// the sample drawing, as an event stream.
enum PenliftAIDemo {
    static func answer(_ text: String) -> AIUpstreamReply {
        func event(_ object: [String: Any]) -> String {
            let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
            return "data: " + String(decoding: data, as: UTF8.self) + "\n\n"
        }
        let body = event(["type": "message_start", "message": ["usage": ["input_tokens": 900]]])
            + event(["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]])
            + event(["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": text]])
            + event(["type": "content_block_stop", "index": 0])
            + event(["type": "message_delta", "delta": ["stop_reason": "end_turn"], "usage": ["output_tokens": 2600]])
            + event(["type": "message_stop"])
        return AIUpstreamReply(status: 200, body: Data(body.utf8))
    }

    static let upstream: @Sendable (Data) -> AIUpstreamReply = { _ in answer(GenerateSample.reply) }
}

/// Uses Generate the way someone with no Claude key does: signs in to a Penlift account
/// and asks Penlift's AI, against a service and a stand-in for Claude held in memory.
@MainActor
enum PenliftAIRehearsal {
    struct Scene {
        let name: String
        let model: AppModel
    }

    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var bodies: [Data] = []
        func add(_ body: Data) { lock.withLock { bodies.append(body) } }
        var last: [String: Any] {
            lock.withLock { bodies.last.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:] }
        }
        var count: Int { lock.withLock { bodies.count } }
    }

    /// A workspace whose account service is in memory, with Generate open.
    private static func workspace(_ server: ReferencePlatformServer) async -> (AppModel, PenliftServerTransport) {
        let model = AppModel(workStore: nil)
        let transport = PenliftServerTransport(server: server)
        model.generate.use(store: MemoryKeyStore(), transport: transport)
        await model.account.use(.platform(server, device: AccountFixtures.descriptor(.mac)))
        await model.account.loadAvailability()
        model.openStudio(.generate)
        model.generate.checkKey()
        return (model, transport)
    }

    private static func signIn(_ model: AppModel, on server: ReferencePlatformServer) async {
        let account = model.account
        account.show(.create)
        account.name = "Mina Okafor"
        account.email = PlatformAccountFixtures.email
        account.password = PlatformAccountFixtures.password
        await account.createAccount()
        try? server.openConfirmationLink(for: PlatformAccountFixtures.email)
        account.confirmedEmail()
        account.email = PlatformAccountFixtures.email
        account.password = PlatformAccountFixtures.password
        await account.signInWithPassword()
        account.notice = nil
        model.generate.checkKey()
        await model.account.refreshAIAllowance()
    }

    /// The Generate panel before and after signing in, for the screenshots.
    static func scenes() async -> [Scene] {
        let waiting = ReferencePlatformServer()
        waiting.aiUpstream = PenliftAIDemo.upstream
        let (signedOut, _) = await workspace(waiting)

        let server = ReferencePlatformServer()
        server.aiUpstream = PenliftAIDemo.upstream
        let (ready, _) = await workspace(server)
        await signIn(ready, on: server)
        ready.generate.idea = GenerateSample.idea
        return [
            Scene(name: "pa1-penlift-ai-sign-in", model: signedOut),
            Scene(name: "pa2-penlift-ai-ready", model: ready),
        ]
    }

    static func run() async -> [String] {
        var failures: [String] = []
        func expect(_ passed: Bool, _ step: String) {
            if !passed { failures.append(step) }
        }
        let server = ReferencePlatformServer()
        server.settings.ai.dailyRequests = 2
        let asked = Asked()
        server.aiUpstream = { body in
            asked.add(body)
            return PenliftAIDemo.answer(GenerateSample.reply)
        }
        let (model, transport) = await workspace(server)
        let session = model.generate
        func settle() async {
            for _ in 0..<600 where session.isWorking {
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
            // The allowance is read again after each answer.
            for _ in 0..<40 { await Task.yield() }
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        func said() -> String {
            if case .failed(let message) = session.state { return message }
            return session.notice ?? ""
        }

        // Nobody signed in and no key: Generate asks for one way or the other, and sends nothing.
        expect(model.account.isAvailable && !model.account.canAskPenliftAI, "Penlift's AI is offered to someone not signed in")
        expect(session.state == .needsKey && !session.usesPenlift, "Generate is ready with no key and no sign-in")
        expect(transport.requests.isEmpty && asked.count == 0, "something was sent before anyone signed in")

        // Signing in to Penlift is enough.
        await signIn(model, on: server)
        expect(model.account.canAskPenliftAI && session.usesPenlift, "a signed-in account cannot ask Penlift's AI")
        expect(session.state == .idle, "Generate still asks for a key after signing in: \(session.state)")
        expect(model.account.aiAllowance?.dailyLimit == 2 && model.account.aiAllowance?.dailyUsed == 0, "the allowance was not read")
        expect(model.account.aiAllowanceLine?.contains("2 of 2") == true, "the allowance reads \(model.account.aiAllowanceLine ?? "nothing")")

        // A drawing, asked through the account.
        session.idea = GenerateSample.idea
        session.generate(on: model.page)
        await settle()
        expect(session.design != nil, "no drawing came back through the account: \(said())")
        if let sent = transport.requests.last {
            let headers = sent.allHTTPHeaderFields ?? [:]
            let body = (sent.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
            expect(sent.url?.absoluteString == "https://ai.invalid/v1/customer/products/penlift/ai/messages", "the request went to \(sent.url?.absoluteString ?? "nowhere")")
            expect(headers["Authorization"]?.hasPrefix("Bearer ") == true && headers["x-api-key"] == nil, "the request was not signed with the account alone")
            expect(body["kind"] as? String == "drawing" && body["system"] == nil && body["model"] == nil, "the app sent more than the conversation")
            expect((body["turns"] as? [[String: String]])?.first?["text"]?.contains(GenerateSample.idea) == true, "the request does not carry the idea")
        } else {
            expect(false, "nothing was sent")
        }
        expect(asked.last["system"] as? String == GeneratePrompt.system, "the service did not use its own instructions")
        expect(model.account.aiAllowance?.dailyUsed == 1, "the allowance shows \(model.account.aiAllowance?.dailyUsed ?? -1) used after one drawing")

        // A summary goes the same way, with the summary's instructions.
        if let summary = try? await session.prepare(kind: .summary, turns: [ClaudeTurn(role: .user, text: "Shorten this.")]) {
            expect(summary.viaPenlift && !summary.signedIn, "a summary is not asked through the account")
            let reply = try? await transport.open(summary.request)
            expect(reply?.status == 200 && asked.last["system"] as? String == WritePrompt.system, "the summary was not asked with its own instructions")
        } else {
            expect(false, "a summary could not be prepared")
        }

        // The day's allowance is used: the next request is refused in words, and nothing reaches Claude.
        let reached = asked.count
        session.idea = "A lighthouse"
        session.generate(on: model.page)
        await settle()
        expect(asked.count == reached, "a request past the allowance reached Claude")
        expect(said().contains("used today's 2 AI requests"), "the refusal reads: \(said())")
        expect(model.account.aiAllowance?.available == false, "the allowance still reads as available")
        expect(model.account.aiAllowanceLine?.contains("tomorrow") == true, "the used-up allowance reads \(model.account.aiAllowanceLine ?? "nothing")")

        // A key of one's own takes over from the account.
        session.use(store: MemoryKeyStore(key: "sk-ant-rehearsal"), transport: transport)
        expect(!session.usesPenlift, "a saved key did not take over from Penlift's AI")
        if let own = try? await session.prepare(kind: .drawing, turns: [ClaudeTurn(role: .user, text: "A kite")]) {
            expect(!own.viaPenlift && own.request.url == ClaudeMessages.endpoint, "a saved key is not sent to Anthropic")
            expect(own.request.value(forHTTPHeaderField: "Authorization") == nil, "the account's sign-in went to Anthropic")
        } else {
            expect(false, "a request with a key could not be prepared")
        }

        // Signed out, with no key, Generate asks again.
        session.use(store: MemoryKeyStore(), transport: transport)
        await model.account.signOut()
        session.checkKey()
        expect(!session.usesPenlift && session.state == .needsKey, "a signed-out account can still ask: \(session.state)")
        expect(model.account.aiAllowance == nil, "the allowance outlived the sign-in")
        return failures
    }
}

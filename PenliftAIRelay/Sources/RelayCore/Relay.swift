import CNCCore
import Foundation

/// Says whose sign-in a token is. The Sasan Platform answers this; the relay keeps no
/// accounts of its own.
public protocol RelayPlatform: Sendable {
    /// The customer's ID, or nil when the platform does not accept the sign-in.
    /// Throws when the platform could not be asked.
    func customer(for token: String) async throws -> String?
}

public struct RelayUpstreamReply: Sendable {
    public var status: Int
    public var body: AsyncThrowingStream<Data, Error>

    public init(status: Int, body: AsyncThrowingStream<Data, Error>) {
        self.status = status
        self.body = body
    }
}

/// Claude's Messages API, as the relay uses it: one request in, a stream of bytes out.
public protocol RelayUpstream: Sendable {
    func send(_ body: Data) async throws -> RelayUpstreamReply
}

public enum RelayAnswer: Sendable {
    case json(status: Int, headers: [String: String], body: Data)
    /// Claude's event stream, passed on as it arrives.
    case stream(AsyncThrowingStream<Data, Error>)
}

/// The Penlift AI relay, without its network: who may ask, how much, and what is passed
/// to Claude. The rules themselves (`AILedger`, `AIRules`) are the app's, in CNCCore.
public actor Relay {
    /// How long a checked sign-in is trusted before the platform is asked again. A
    /// sign-in ended on the platform stops working here within this time.
    public static let signInTrust: TimeInterval = 60

    private let platform: any RelayPlatform
    private let upstream: (any RelayUpstream)?
    private let store: any LedgerStore
    private let settings: AISettings
    private let now: @Sendable () -> Date
    private let log: @Sendable (String) -> Void

    private var ledger: AILedger?
    private var checked: [String: (customer: String, at: Date)] = [:]

    /// With no upstream there is no key: the relay answers, and says AI is not set up.
    public init(
        platform: any RelayPlatform, upstream: (any RelayUpstream)?, store: any LedgerStore,
        settings: AISettings = AISettings(), now: @escaping @Sendable () -> Date = { Date() },
        log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.platform = platform
        self.upstream = upstream
        self.store = store
        self.settings = settings
        self.now = now
        self.log = log
    }

    // MARK: The two calls

    /// What the customer has left today and this month.
    public func allowance(authorization: String?) async -> RelayAnswer {
        let customer: String
        switch await identify(authorization) {
        case .success(let id): customer = id
        case .failure(let refusal): return refusal.answer
        }
        guard let book = book() else { return Refusal.broken.answer }
        let allowance = book.allowance(of: customer, at: now(), settings: settings, configured: upstream != nil)
        guard let body = try? AccountJSON.encoder().encode(allowance) else { return Refusal.broken.answer }
        return .json(status: 200, headers: ["Content-Type": "application/json"], body: body)
    }

    /// One request to Claude for a drawing or a summary.
    public func messages(authorization: String?, body: Data) async -> RelayAnswer {
        let customer: String
        switch await identify(authorization) {
        case .success(let id): customer = id
        case .failure(let refusal): return refusal.answer
        }
        guard let asked = try? AccountJSON.decoder().decode(AIMessagesRequest.self, from: body) else {
            return Refusal(400, "invalid_json", "The request could not be read.").answer
        }
        guard var book = book() else { return Refusal.broken.answer }
        let grant: AIGrant
        switch book.grant(asked, to: customer, at: now(), settings: settings, configured: upstream != nil) {
        case .success(let given):
            grant = given
        case .failure(let refused):
            return Refusal(refused.status, refused.code, refused.message, retryAfter: refused.retryAfter).answer
        }
        // The count is on disk before Claude is asked: a crash never gives a request away.
        guard keep(book) else { return Refusal.broken.answer }
        guard let upstream else {
            close(grant, usage: nil)
            return Refusal.busy.answer
        }

        let reply: RelayUpstreamReply
        do {
            reply = try await upstream.send(grant.upstreamBody)
        } catch {
            log("claude unreachable: \(type(of: error))")
            close(grant, usage: nil)
            return Refusal.busy.answer
        }
        guard reply.status == 200 else {
            // What Claude said about the failure is for the owner's log, not the customer.
            log("claude answered \(reply.status)")
            close(grant, usage: nil)
            return Refusal.busy.answer
        }
        return .stream(passingOn(reply.body, for: grant))
    }

    /// Dollars spent on Claude this month, for the owner's log.
    public func spendThisMonthUSD() -> Double {
        book()?.spend(inMonthOf: now()) ?? 0
    }

    // MARK: Passing the answer on

    /// Hands Claude's bytes on unchanged, reading what the request used as they pass, and
    /// closes the request when the stream ends, however it ends.
    private func passingOn(_ body: AsyncThrowingStream<Data, Error>, for grant: AIGrant) -> AsyncThrowingStream<Data, Error> {
        let (stream, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        let pump = Task {
            var meter = AIUsageMeter()
            var line = Data()
            var bytes = 0
            var failure: Error?
            do {
                for try await chunk in body {
                    bytes += chunk.count
                    for byte in chunk {
                        if byte == 0x0A {
                            meter.read(line: String(decoding: line, as: UTF8.self))
                            line.removeAll(keepingCapacity: true)
                        } else if line.count < 1_000_000 {
                            line.append(byte)
                        }
                    }
                    continuation.yield(chunk)
                }
            } catch {
                failure = error
            }
            let whole = failure == nil && !Task.isCancelled
            if let failure { continuation.finish(throwing: failure) } else { continuation.finish() }
            self.close(grant, usage: Self.usage(read: meter.usage, whole: whole, sent: grant.upstreamBody.count, received: bytes))
        }
        continuation.onTermination = { _ in pump.cancel() }
        return stream
    }

    /// What to charge. Claude reports the output at the very end, so a reply cut short has
    /// to be estimated, and the estimate errs high: the budget is never understated.
    static func usage(read: AIUsage?, whole: Bool, sent: Int, received: Int) -> AIUsage {
        if whole, let read, read.inputTokens > 0 { return read }
        let input = (read?.inputTokens ?? 0) > 0 ? read!.inputTokens : max(sent / 3, 1)
        return AIUsage(inputTokens: input, outputTokens: max(read?.outputTokens ?? 0, received / 4))
    }

    private func close(_ grant: AIGrant, usage: AIUsage?) {
        guard var book = book() else { return }
        book.finish(grant, usage: usage, settings: settings)
        if !keep(book) { log("the ledger could not be saved after a request") }
    }

    // MARK: Who is asking

    private func identify(_ authorization: String?) async -> Result<String, Refusal> {
        guard let token = Self.bearer(authorization) else { return .failure(.signedOut) }
        let time = now()
        if let known = checked[token], time.timeIntervalSince(known.at) < Self.signInTrust, time >= known.at {
            return .success(known.customer)
        }
        checked[token] = nil
        do {
            guard let customer = try await platform.customer(for: token), !customer.isEmpty else {
                return .failure(.signedOut)
            }
            if checked.count > 5_000 {
                checked = checked.filter { time.timeIntervalSince($0.value.at) < Self.signInTrust }
            }
            checked[token] = (customer, time)
            return .success(customer)
        } catch {
            log("platform unreachable: \(type(of: error))")
            return .failure(Refusal(503, "sign_in_unchecked", "Penlift could not check your sign-in just now. Try again in a moment.", retryAfter: 10))
        }
    }

    static func bearer(_ authorization: String?) -> String? {
        guard let authorization else { return nil }
        let parts = authorization.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return nil }
        let token = parts[1].trimmingCharacters(in: .whitespaces)
        return token.isEmpty || token.count > 4_096 ? nil : token
    }

    // MARK: The ledger

    private func book() -> AILedger? {
        if let ledger { return ledger }
        do {
            let loaded = try store.load()
            ledger = loaded
            return loaded
        } catch {
            log("the ledger could not be read: \(type(of: error))")
            return nil
        }
    }

    private func keep(_ book: AILedger) -> Bool {
        do {
            try store.save(book)
            ledger = book
            return true
        } catch {
            log("the ledger could not be saved: \(type(of: error))")
            return false
        }
    }
}

/// An answer in place of Claude's, in the platform's own error shape, which the app reads.
struct Refusal: Error {
    var status: Int
    var code: String
    var message: String
    var retryAfter: Int?

    init(_ status: Int, _ code: String, _ message: String, retryAfter: Int? = nil) {
        self.status = status
        self.code = code
        self.message = message
        self.retryAfter = retryAfter
    }

    static let signedOut = Refusal(401, "unauthorized", "Sign in to your Penlift account to use Penlift's AI.")
    static let busy = Refusal(503, "ai_unavailable", "Penlift's AI is busy. Try again in a moment.")
    static let broken = Refusal(503, "server_error", "Penlift's AI has a problem on its side. Try again later.")

    var answer: RelayAnswer {
        var detail: [String: Any] = ["code": code, "message": message]
        if let retryAfter { detail["retry_after"] = retryAfter }
        let body = (try? JSONSerialization.data(withJSONObject: ["error": detail], options: [.sortedKeys])) ?? Data()
        var headers = ["Content-Type": "application/json"]
        if let retryAfter { headers["Retry-After"] = String(retryAfter) }
        return .json(status: status, headers: headers, body: body)
    }
}

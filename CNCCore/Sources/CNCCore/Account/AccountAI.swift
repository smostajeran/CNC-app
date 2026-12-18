import Foundation

/// What Penlift's own AI is asked for. The service writes the instructions for each kind
/// itself, so a signed-in account can ask for a drawing or a summary and nothing else.
public enum AIKind: String, Codable, Sendable {
    case drawing
    case summary

    /// The instructions the service gives Claude for this kind of request.
    public var system: String {
        switch self {
        case .drawing: return GeneratePrompt.system
        case .summary: return WritePrompt.system
        }
    }
}

/// The body of `POST /me/ai/messages`: the conversation so far, ending with what the
/// person asks now. The answer is Claude's own event stream, passed through.
public struct AIMessagesRequest: Codable, Equatable, Sendable {
    public struct Turn: Codable, Equatable, Sendable {
        public var role: ClaudeTurn.Role
        public var text: String

        public init(role: ClaudeTurn.Role, text: String) {
            self.role = role
            self.text = text
        }
    }

    public var kind: AIKind
    public var turns: [Turn]

    public init(kind: AIKind, turns: [ClaudeTurn]) {
        self.kind = kind
        self.turns = turns.map { Turn(role: $0.role, text: $0.text) }
    }
}

/// The limits the service keeps Penlift's AI to.
public struct AISettings: Equatable, Sendable {
    /// Requests one account may make in a day and in a month, counted in UTC.
    public var dailyRequests = 5
    public var monthlyRequests = 30
    /// What the whole service may spend in a month. Reaching it pauses the AI for everyone.
    public var monthlyCeilingUSD = 50.0
    public var maxTurns = 9
    /// The most characters a request's turns may hold, by kind.
    public var maxDrawingCharacters = 40_000
    public var maxSummaryCharacters = 120_000
    /// Claude's price, used to count what has been spent.
    public var inputUSDPerMillionTokens = 4.0
    public var outputUSDPerMillionTokens = 20.0

    public init() {}

    public func maxCharacters(for kind: AIKind) -> Int {
        switch kind {
        case .drawing: return maxDrawingCharacters
        case .summary: return maxSummaryCharacters
        }
    }
}

/// What one request used, as Claude reports it.
public struct AIUsage: Equatable, Sendable {
    public var inputTokens: Int
    public var outputTokens: Int

    public init(inputTokens: Int, outputTokens: Int) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
    }

    public func costUSD(_ settings: AISettings) -> Double {
        Double(inputTokens) * settings.inputUSDPerMillionTokens / 1_000_000
            + Double(outputTokens) * settings.outputUSDPerMillionTokens / 1_000_000
    }
}

/// The answer to `GET /me/ai`: whether this account can ask now, and what it has used.
public struct AIAllowance: Codable, Equatable, Sendable {
    public var available: Bool
    /// Why not, when it is not: `allowance_used`, `paused` or `not_configured`.
    public var reason: String?
    public var dailyLimit: Int
    public var dailyUsed: Int
    public var monthlyLimit: Int
    public var monthlyUsed: Int
    /// When a used-up allowance, or a paused service, starts again.
    public var resetsAt: Date?

    public init(
        available: Bool, reason: String? = nil, dailyLimit: Int, dailyUsed: Int,
        monthlyLimit: Int, monthlyUsed: Int, resetsAt: Date? = nil
    ) {
        self.available = available
        self.reason = reason
        self.dailyLimit = dailyLimit
        self.dailyUsed = dailyUsed
        self.monthlyLimit = monthlyLimit
        self.monthlyUsed = monthlyUsed
        self.resetsAt = resetsAt
    }
}

/// What Claude answered, for a service that reads the whole answer before passing it on.
public struct AIUpstreamReply: Equatable, Sendable {
    public var status: Int
    public var body: Data

    public init(status: Int, body: Data) {
        self.status = status
        self.body = body
    }
}

/// Leave to send one request to Claude: counted against the account when given, and
/// closed with what the request used, or given back when nothing came of it.
public struct AIGrant: Equatable, Sendable {
    public let id: String
    /// The whole request for Claude's Messages API, with the service's instructions.
    public let upstreamBody: Data
}

public enum AIBegin: Sendable {
    case granted(AIGrant)
    /// The answer to send instead.
    case refused(AccountHTTPResponse)
}

/// Reads what a request used out of Claude's event stream, a line at a time.
public struct AIUsageMeter: Sendable {
    private var input: Int?
    private var output: Int?

    public init() {}

    public var usage: AIUsage? {
        guard input != nil || output != nil else { return nil }
        return AIUsage(inputTokens: input ?? 0, outputTokens: output ?? 0)
    }

    public mutating func read(line: String) {
        guard line.hasPrefix("data:") else { return }
        let payload = line.dropFirst("data:".count).trimmingCharacters(in: .whitespaces)
        guard let event = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else { return }
        switch event["type"] as? String {
        case "message_start":
            guard let usage = (event["message"] as? [String: Any])?["usage"] as? [String: Any] else { return }
            // Cached input is counted as input: the spend is never understated.
            let parts = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"]
            input = parts.reduce(0) { $0 + ((usage[$1] as? Int) ?? 0) }
            if let first = usage["output_tokens"] as? Int, output == nil, first > 1 { output = first }
        case "message_delta":
            guard let usage = event["usage"] as? [String: Any] else { return }
            if let total = usage["output_tokens"] as? Int { output = total }
        default:
            break
        }
    }
}

/// Days and months as the allowance counts them: in UTC.
enum AICalendar {
    static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    static func day(_ date: Date) -> String {
        let parts = utc.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func month(_ date: Date) -> String {
        String(day(date).prefix(7))
    }

    static func nextDay(after date: Date) -> Date {
        utc.date(byAdding: .day, value: 1, to: utc.startOfDay(for: date)) ?? date.addingTimeInterval(86_400)
    }

    static func nextMonth(after date: Date) -> Date {
        let parts = utc.dateComponents([.year, .month], from: date)
        let start = utc.date(from: parts) ?? date
        return utc.date(byAdding: .month, value: 1, to: start) ?? date.addingTimeInterval(31 * 86_400)
    }
}

/// Checks a request before anything is sent to Claude.
enum AIRules {
    enum Refusal: Equatable {
        case invalid(String)
        case tooLarge(String)
    }

    static func check(_ request: AIMessagesRequest, settings: AISettings) -> Refusal? {
        let turns = request.turns
        guard !turns.isEmpty else { return .invalid("Say what you would like first.") }
        guard turns.count <= settings.maxTurns else {
            return .invalid("This conversation is too long. Start a new one.")
        }
        for (index, turn) in turns.enumerated() {
            let expected: ClaudeTurn.Role = index % 2 == 0 ? .user : .assistant
            guard turn.role == expected else { return .invalid("The conversation is out of order.") }
            guard !turn.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .invalid("Part of the conversation is empty.")
            }
        }
        guard turns.count % 2 == 1 else { return .invalid("The conversation is out of order.") }
        let size = turns.reduce(0) { $0 + $1.text.count }
        guard size <= settings.maxCharacters(for: request.kind) else {
            return .tooLarge("That is too long for Penlift's AI. Shorten it, or use your own key.")
        }
        return nil
    }

    static func upstreamBody(for request: AIMessagesRequest) throws -> Data {
        try ClaudeMessages.body(
            system: request.kind.system,
            turns: request.turns.map { ClaudeTurn(role: $0.role, text: $0.text) }
        )
    }
}

/// Turns an answer that is not Claude's stream into words for the customer.
public enum AIRefusal {
    public static func failure(status: Int, body: Data) -> ClaudeFailure {
        if let said = try? AccountJSON.decoder().decode(AccountErrorEnvelope.self, from: body).error,
           status != 401, let message = said.message?.trimmingCharacters(in: .whitespacesAndNewlines), !message.isEmpty {
            return .other(String(message.prefix(240)))
        }
        if status == 401 {
            return .other("Your Penlift sign-in has ended. Sign in again to use Penlift's AI.")
        }
        return .other("Penlift's AI answered with an error (\(status)). Try again.")
    }
}

/// What Penlift's AI has been asked, by whom, and what it has cost: the whole state of
/// the service that relays requests to Claude. It knows nothing about sign-ins; whoever
/// uses it says which customer is asking.
public struct AILedger: Codable, Equatable, Sendable {
    /// An answer to send in place of Claude's.
    public struct Refused: Error, Equatable, Sendable {
        public var status: Int
        public var code: String
        public var message: String
        public var retryAfter: Int?
    }

    private struct Meter: Codable, Equatable {
        var day: String
        var dayCount: Int
        var month: String
        var monthCount: Int
    }

    private struct Open: Codable, Equatable {
        var customerId: String
        var day: String
        var month: String
        var startedAt: Date
    }

    private var meters: [String: Meter] = [:]
    /// Dollars spent on Claude, by month ("2026-12").
    private var spend: [String: Double] = [:]
    private var open: [String: Open] = [:]
    private var counter = 0

    public init() {}

    private func meter(of customerId: String, at now: Date) -> Meter {
        let day = AICalendar.day(now), month = AICalendar.month(now)
        var meter = meters[customerId] ?? Meter(day: day, dayCount: 0, month: month, monthCount: 0)
        if meter.day != day { meter.day = day; meter.dayCount = 0 }
        if meter.month != month { meter.month = month; meter.monthCount = 0 }
        return meter
    }

    public func spend(inMonthOf date: Date) -> Double {
        spend[AICalendar.month(date)] ?? 0
    }

    /// Whether this customer can ask now, and what they have used.
    public func allowance(of customerId: String, at now: Date, settings: AISettings, configured: Bool) -> AIAllowance {
        let used = meter(of: customerId, at: now)
        var answer = AIAllowance(
            available: true, dailyLimit: settings.dailyRequests, dailyUsed: used.dayCount,
            monthlyLimit: settings.monthlyRequests, monthlyUsed: used.monthCount
        )
        if !configured {
            answer.available = false
            answer.reason = "not_configured"
        } else if (spend[used.month] ?? 0) >= settings.monthlyCeilingUSD {
            answer.available = false
            answer.reason = "paused"
            answer.resetsAt = AICalendar.nextMonth(after: now)
        } else if used.monthCount >= settings.monthlyRequests {
            answer.available = false
            answer.reason = "allowance_used"
            answer.resetsAt = AICalendar.nextMonth(after: now)
        } else if used.dayCount >= settings.dailyRequests {
            answer.available = false
            answer.reason = "allowance_used"
            answer.resetsAt = AICalendar.nextDay(after: now)
        }
        return answer
    }

    /// Checks a request and counts it against the customer. Close the grant with `finish`.
    public mutating func grant(
        _ asked: AIMessagesRequest, to customerId: String, at now: Date, settings: AISettings, configured: Bool
    ) -> Result<AIGrant, Refused> {
        switch AIRules.check(asked, settings: settings) {
        case .invalid(let message):
            return .failure(Refused(status: 422, code: "validation_failed", message: message))
        case .tooLarge(let message):
            return .failure(Refused(status: 413, code: "too_large", message: message))
        case nil:
            break
        }
        let state = allowance(of: customerId, at: now, settings: settings, configured: configured)
        if !state.available {
            let wait = state.resetsAt.map { max(Int($0.timeIntervalSince(now).rounded(.up)), 1) }
            switch state.reason {
            case "not_configured":
                return .failure(Refused(
                    status: 503, code: "ai_not_configured", message: "Penlift's AI is not set up yet. Use your own key for now."
                ))
            case "paused":
                return .failure(Refused(
                    status: 503, code: "ai_paused",
                    message: "Penlift's AI is resting until next month. Use your own key until then.", retryAfter: wait
                ))
            default:
                let whole = state.monthlyUsed >= state.monthlyLimit
                return .failure(Refused(
                    status: 409, code: "ai_allowance_used",
                    message: whole
                        ? "You have used this month's \(state.monthlyLimit) AI requests. They come back next month."
                        : "You have used today's \(state.dailyLimit) AI requests. They come back tomorrow.",
                    retryAfter: wait
                ))
            }
        }
        guard let body = try? AIRules.upstreamBody(for: asked) else {
            return .failure(Refused(status: 500, code: "server_error", message: "The request could not be written."))
        }
        var used = meter(of: customerId, at: now)
        used.dayCount += 1
        used.monthCount += 1
        meters[customerId] = used
        // A request never closed, because the service stopped, is forgotten after an hour.
        open = open.filter { $0.value.startedAt > now.addingTimeInterval(-3600) }
        counter += 1
        let grant = AIGrant(id: "aig_\(counter)_\(UUID().uuidString.prefix(8).lowercased())", upstreamBody: body)
        open[grant.id] = Open(customerId: customerId, day: used.day, month: used.month, startedAt: now)
        return .success(grant)
    }

    /// Closes a request with what it used. With no usage, nothing came back from Claude
    /// and the request is given back to the customer. Closing twice changes nothing.
    public mutating func finish(_ grant: AIGrant, usage: AIUsage?, settings: AISettings) {
        guard let record = open.removeValue(forKey: grant.id) else { return }
        if let usage {
            spend[record.month, default: 0] += usage.costUSD(settings)
        } else if var used = meters[record.customerId] {
            if used.day == record.day { used.dayCount = max(used.dayCount - 1, 0) }
            if used.month == record.month { used.monthCount = max(used.monthCount - 1, 0) }
            meters[record.customerId] = used
        }
    }

    /// Forgets a customer's counts. What was spent stays: it was spent.
    public mutating func forget(_ customerId: String) {
        meters[customerId] = nil
        open = open.filter { $0.value.customerId != customerId }
    }
}

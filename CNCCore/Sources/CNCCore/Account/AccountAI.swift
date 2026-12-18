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

import Foundation

/// One turn of the conversation with the model.
public struct ClaudeTurn: Equatable, Sendable {
    public enum Role: String, Codable, Sendable {
        case user
        case assistant
    }

    public var role: Role
    public var text: String

    public init(role: Role, text: String) {
        self.role = role
        self.text = text
    }
}

/// What a request to Claude is paid with.
public enum ClaudeCredential: Equatable, Sendable {
    /// An API key from the Claude Console.
    case apiKey(String)
    /// A short-lived token from a Claude Console sign-in.
    case accessToken(String)

    /// The key or token itself, with any pasted space around it removed.
    public var secret: String {
        switch self {
        case .apiKey(let value), .accessToken(let value):
            return value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}

/// The request Generate sends to the Claude Messages API. Only what is needed to build
/// it lives here; the app owns the network call and the key.
public enum ClaudeMessages {
    public static let model = "claude-opus-5-5"
    public static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    static let apiVersion = "2026-10-21"
    /// Lets the API answer with its recommended fallback model when the first declines.
    static let fallbackBeta = "server-side-fallback-2026-07-01"
    /// Room for a detailed drawing. A reply that still runs out is shown as far as it got.
    static let maxTokens = 64000

    public static func headers(apiKey: String) -> [String: String] {
        headers(.apiKey(apiKey))
    }

    /// A key goes in its own header; a sign-in's token goes in `Authorization`.
    public static func headers(_ credential: ClaudeCredential) -> [String: String] {
        var headers = [
            "Content-Type": "application/json",
            "anthropic-version": apiVersion,
            "anthropic-beta": fallbackBeta,
        ]
        switch credential {
        case .apiKey:
            headers["x-api-key"] = credential.secret
        case .accessToken:
            headers["Authorization"] = "Bearer \(credential.secret)"
        }
        return headers
    }

    /// The request body. The model always thinks before it answers and rejects sampling
    /// settings, so neither is sent; `effort` is how hard it works on the drawing.
    public static func body(system: String, turns: [ClaudeTurn]) throws -> Data {
        let body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "stream": true,
            "system": system,
            "messages": turns.map { ["role": $0.role.rawValue, "content": $0.text] },
            // Medium is the model's own default. High thought for many minutes before
            // the first line of a drawing arrived.
            "output_config": ["effort": "medium"],
            // A summary of the thinking, streamed, so the wait can show what is going on.
            "thinking": ["type": "adaptive", "display": "summarized"],
            "fallbacks": "default",
        ]
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }
}

/// Collects a streamed reply, one line of the event stream at a time.
public struct ClaudeStream: Equatable, Sendable {
    /// The reply's text so far.
    public private(set) var text = ""
    /// The summary of the model's thinking so far. It comes before the text.
    public private(set) var thinking = ""
    public private(set) var stopReason: String?
    public private(set) var failure: ClaudeFailure?
    /// The model has begun, though it may still be thinking with no text yet.
    public private(set) var hasStarted = false
    /// The stream said the message is over.
    public private(set) var isFinished = false

    public init() {}

    /// The model finished what it was writing, as against running out of room.
    public var isComplete: Bool {
        stopReason == "end_turn" || stopReason == "stop_sequence"
    }

    /// The last line of the thinking so far, short enough to show while waiting.
    public var latestThought: String? {
        let marks = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "*#"))
        let line = thinking.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: marks) }
            .last { !$0.isEmpty }
        guard let line else { return nil }
        let limit = 160
        return line.count > limit ? "…" + line.suffix(limit - 1) : line
    }

    public mutating func consume(line: String) {
        guard line.hasPrefix("data:") else { return }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard let event = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
              let type = event["type"] as? String else { return }
        switch type {
        case "message_start":
            hasStarted = true
        case "content_block_start":
            // A fallback model starts the reply again from the beginning.
            if (event["content_block"] as? [String: Any])?["type"] as? String == "fallback" {
                text = ""
                thinking = ""
            }
        case "content_block_delta":
            guard let delta = event["delta"] as? [String: Any] else { return }
            if delta["type"] as? String == "text_delta", let piece = delta["text"] as? String {
                text += piece
            } else if delta["type"] as? String == "thinking_delta", let piece = delta["thinking"] as? String {
                thinking += piece
            }
        case "message_delta":
            guard let reason = (event["delta"] as? [String: Any])?["stop_reason"] as? String else { return }
            stopReason = reason
            if reason == "refusal" { failure = .refused }
        case "message_stop":
            isFinished = true
        case "error":
            let error = event["error"] as? [String: Any]
            failure = ClaudeFailure(
                type: error?["type"] as? String ?? "",
                message: error?["message"] as? String ?? "",
                status: nil
            )
        default:
            break
        }
    }
}

/// Why a drawing could not be generated, in terms a person can act on.
public enum ClaudeFailure: Error, Equatable, Sendable, LocalizedError {
    case badKey
    case noCredit
    case rateLimited
    case overloaded
    case refused
    case tooLong
    /// The reply's whole allowance went on thinking; no drawing was started.
    case plannedTooLong
    case offline
    case other(String)

    /// From an HTTP error reply. `key` is cut out of any message that would repeat it.
    public init(status: Int, body: Data, redacting key: String? = nil) {
        let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        let error = json?["error"] as? [String: Any]
        let details = error?["details"] as? [String: Any]
        if details?["error_code"] as? String == "enforced_spend_limit_reached" {
            self = .noCredit
            return
        }
        self.init(
            type: error?["type"] as? String ?? "",
            message: error?["message"] as? String ?? "",
            status: status,
            redacting: key
        )
    }

    init(type: String, message: String, status: Int?, redacting key: String? = nil) {
        switch (type, status) {
        case ("authentication_error", _), (_, 401): self = .badKey
        case ("billing_error", _), (_, 402): self = .noCredit
        case ("rate_limit_error", _), (_, 429): self = .rateLimited
        case ("overloaded_error", _), (_, 529): self = .overloaded
        case ("request_too_large", _), (_, 413): self = .tooLong
        default:
            var text = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if let key = key?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
                text = text.replacingOccurrences(of: key, with: "[key]")
            }
            if text.isEmpty {
                text = status.map { "Anthropic answered with an error (\($0)). Try again." }
                    ?? "Anthropic answered with an error. Try again."
            }
            self = .other(String(text.prefix(240)))
        }
    }

    /// The failure in plain words. With a sign-in there is no key to talk about.
    public func explanation(signedIn: Bool) -> String {
        if signedIn {
            switch self {
            case .badKey:
                return "Your Claude sign-in was not accepted. Sign in again."
            case .noCredit:
                return "The Claude Console account you signed in with has no API credit left. Add credit in the Console, then try again."
            case .rateLimited:
                return "Too many requests for this account just now. Wait a minute and try again."
            default:
                break
            }
        }
        return errorDescription ?? "Something went wrong. Try again."
    }

    public var errorDescription: String? {
        switch self {
        case .badKey:
            return "That API key was not accepted. Check it and enter it again."
        case .noCredit:
            return "The Anthropic account for this key has no credit left. Add credit in the Anthropic Console, then try again."
        case .rateLimited:
            return "Too many requests for this key just now. Wait a minute and try again."
        case .overloaded:
            return "Claude is busy right now. Try again in a moment."
        case .refused:
            return "Claude declined to draw that. Try a different idea."
        case .tooLong:
            return "The drawing was too long to finish. Ask for something simpler or with less detail."
        case .plannedTooLong:
            return "Claude used up its allowance planning and never started the drawing. Nothing was drawn. "
                + "Try again, or ask for something simpler."
        case .offline:
            return "Could not reach Anthropic. Check the internet connection and try again."
        case .other(let message):
            return message
        }
    }
}

/// Words for how long a drawing has been awaited.
public enum GenerateWait {
    public static func elapsed(_ seconds: Int) -> String {
        let seconds = max(0, seconds)
        return seconds < 60 ? "\(seconds) s" : "\(seconds / 60) min \(seconds % 60) s"
    }
}

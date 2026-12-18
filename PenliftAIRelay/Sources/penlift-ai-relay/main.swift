import AsyncHTTPClient
import CNCCore
import Foundation
import HTTPTypes
import Hummingbird
import NIOCore
import NIOFoundationCompat
import RelayCore

// The Penlift AI relay. Everything it is told comes from its environment; nothing secret
// is in this repository. See docs/account/relay.md.

func say(_ text: String) {
    FileHandle.standardError.write(Data("penlift-ai-relay: \(text)\n".utf8))
}

func setting(_ name: String) -> String? {
    guard let value = ProcessInfo.processInfo.environment[name]?.trimmingCharacters(in: .whitespacesAndNewlines),
          !value.isEmpty else { return nil }
    return value
}

/// HTTPS only, except to this machine, where the tests run their stand-ins.
func address(_ name: String, default fallback: URL? = nil) -> URL? {
    guard let text = setting(name) else { return fallback }
    guard let url = URL(string: text), let host = url.host else { return nil }
    let local = ["127.0.0.1", "localhost"].contains(host)
    return url.scheme == "https" || (url.scheme == "http" && local) ? url : nil
}

/// Asks the Sasan Platform whose sign-in a token is.
struct PlatformCheck: RelayPlatform {
    let base: URL

    func customer(for token: String) async throws -> String? {
        var request = HTTPClientRequest(url: base.appendingPathComponent("v1/customer/me").absoluteString)
        request.method = .GET
        request.headers.add(name: "Authorization", value: "Bearer \(token)")
        request.headers.add(name: "Accept", value: "application/json")
        let response = try await HTTPClient.shared.execute(request, timeout: .seconds(10))
        let body = try await response.body.collect(upTo: 64 * 1024)
        switch response.status.code {
        case 200:
            let json = try JSONSerialization.jsonObject(with: Data(buffer: body)) as? [String: Any]
            guard let id = (json?["customer"] as? [String: Any])?["id"] as? String else {
                throw RelayFault.unreadable
            }
            return id
        case 401, 403:
            return nil
        default:
            throw RelayFault.status(Int(response.status.code))
        }
    }
}

enum RelayFault: Error {
    case unreadable
    case status(Int)
}

/// Claude's Messages API, with the key only this service holds.
struct Claude: RelayUpstream {
    let endpoint: URL
    let key: String

    func send(_ body: Data) async throws -> RelayUpstreamReply {
        var request = HTTPClientRequest(url: endpoint.absoluteString)
        request.method = .POST
        for (name, value) in ClaudeMessages.headers(apiKey: key) {
            request.headers.add(name: name, value: value)
        }
        request.body = .bytes(ByteBuffer(data: body))
        // A detailed drawing can take many minutes to come back.
        let response = try await HTTPClient.shared.execute(request, timeout: .minutes(20))
        let status = Int(response.status.code)
        guard status == 200 else {
            // The kind of failure, for the owner. Never the words of the request.
            let said = try? await response.body.collect(upTo: 8 * 1024)
            let json = said.flatMap { try? JSONSerialization.jsonObject(with: Data(buffer: $0)) as? [String: Any] }
            let kind = (json?["error"] as? [String: Any])?["type"] as? String ?? "unknown"
            say("claude refused a request: \(status) \(kind)")
            return RelayUpstreamReply(status: status, body: AsyncThrowingStream { $0.finish() })
        }
        let (stream, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        let reading = Task {
            do {
                for try await buffer in response.body {
                    continuation.yield(Data(buffer: buffer))
                }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in reading.cancel() }
        return RelayUpstreamReply(status: status, body: stream)
    }
}

func respond(_ answer: RelayAnswer) -> Response {
    switch answer {
    case .json(let status, let headers, let body):
        var fields = HTTPFields()
        for (name, value) in headers {
            if let field = HTTPField.Name(name) { fields[field] = value }
        }
        fields[.cacheControl] = "no-store"
        return Response(status: .init(code: status), headers: fields, body: .init(byteBuffer: ByteBuffer(data: body)))
    case .stream(let stream):
        var fields: HTTPFields = [.contentType: "text/event-stream", .cacheControl: "no-store"]
        // Asks a proxy in front not to hold the stream back.
        if let unbuffered = HTTPField.Name("X-Accel-Buffering") { fields[unbuffered] = "no" }
        return Response(status: .ok, headers: fields, body: ResponseBody { writer in
            for try await chunk in stream {
                try await writer.write(ByteBuffer(data: chunk))
            }
            try await writer.finish(nil)
        })
    }
}

// MARK: Settings

guard let platformURL = address("PLATFORM_URL") else {
    say("PLATFORM_URL is missing or is not an HTTPS address. It is the Sasan Platform's address.")
    exit(2)
}
guard let claudeURL = address("ANTHROPIC_API_URL", default: ClaudeMessages.endpoint) else {
    say("ANTHROPIC_API_URL is not an HTTPS address.")
    exit(2)
}

var limits = AISettings()
if let text = setting("AI_DAILY_REQUESTS") {
    guard let value = Int(text), value > 0 else { say("AI_DAILY_REQUESTS is not a whole number above 0."); exit(2) }
    limits.dailyRequests = value
}
if let text = setting("AI_MONTHLY_REQUESTS") {
    guard let value = Int(text), value > 0 else { say("AI_MONTHLY_REQUESTS is not a whole number above 0."); exit(2) }
    limits.monthlyRequests = value
}
if let text = setting("AI_MONTHLY_BUDGET_USD") {
    guard let value = Double(text), value >= 0 else { say("AI_MONTHLY_BUDGET_USD is not an amount."); exit(2) }
    limits.monthlyCeilingUSD = value
}
guard let port = Int(setting("PORT") ?? "8080"), (1...65_535).contains(port) else {
    say("PORT is not a port number.")
    exit(2)
}

// Every interface by default, as a container needs; a test on a desk can say 127.0.0.1.
let host = setting("HOST") ?? "0.0.0.0"

let ledgerFile = URL(fileURLWithPath: setting("LEDGER_PATH") ?? "/data/ledger.json")
let store = FileLedgerStore(ledgerFile)
do {
    // Read, and written back, before anything is served: a folder that cannot be written
    // to, or a file that cannot be read, is found now and not on a customer's request.
    try store.save(try store.load())
} catch {
    say("the ledger at \(ledgerFile.path) cannot be read or written: \(error)")
    exit(3)
}

let key = setting("ANTHROPIC_API_KEY")
let relay = Relay(
    platform: PlatformCheck(base: platformURL),
    upstream: key.map { Claude(endpoint: claudeURL, key: $0) },
    store: store, settings: limits, log: { say($0) }
)

say("platform \(platformURL.host ?? "?"), key \(key == nil ? "NOT SET: AI is off" : "set"), "
    + "\(limits.dailyRequests) a day and \(limits.monthlyRequests) a month per account, "
    + "budget $\(limits.monthlyCeilingUSD) a month, ledger \(ledgerFile.path), port \(port)")

// MARK: Routes

let router = Router()
router.get("health") { _, _ in "ok" }
router.get("v1/customer/products/penlift/ai") { request, _ in
    respond(await relay.allowance(authorization: request.headers[.authorization]))
}
router.post("v1/customer/products/penlift/ai/messages") { request, _ -> Response in
    var request = request
    let authorization = request.headers[.authorization]
    guard let body = try? await request.collectBody(upTo: 1_500_000) else {
        return respond(.json(
            status: 413, headers: ["Content-Type": "application/json"],
            body: Data(#"{"error":{"code":"too_large","message":"That is too much to send at once."}}"#.utf8)
        ))
    }
    return respond(await relay.messages(authorization: authorization, body: Data(buffer: body)))
}

let app = Application(
    router: router,
    configuration: .init(address: .hostname(host, port: port), serverName: "penlift-ai-relay")
)
try await app.runService()

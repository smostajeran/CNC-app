import XCTest
@testable import CNCCore

final class ClaudeMessagesTests: XCTestCase {
    private let key = "sk-ant-test-0000-not-a-real-key"

    private func body(_ turns: [ClaudeTurn] = [ClaudeTurn(role: .user, text: "Draw a kettle")]) throws -> [String: Any] {
        let data = try ClaudeMessages.body(system: "You draw.", turns: turns)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: - Request

    func testRequestGoesToTheMessagesEndpoint() {
        XCTAssertEqual(ClaudeMessages.endpoint.absoluteString, "https://api.anthropic.com/v1/messages")
    }

    func testHeadersCarryTheKeyTheVersionAndTheFallbackBeta() {
        let headers = ClaudeMessages.headers(apiKey: key)
        XCTAssertEqual(headers["x-api-key"], key)
        XCTAssertEqual(headers["anthropic-version"], "2026-10-21")
        XCTAssertEqual(headers["anthropic-beta"], "server-side-fallback-2026-07-01")
        XCTAssertEqual(headers["Content-Type"], "application/json")
    }

    func testASignInTokenGoesInTheAuthorizationHeaderAndNoKeyIsSent() {
        let headers = ClaudeMessages.headers(.accessToken("  token-from-sign-in\n"))
        XCTAssertEqual(headers["Authorization"], "Bearer token-from-sign-in")
        XCTAssertNil(headers["x-api-key"])
        XCTAssertEqual(headers["anthropic-version"], ClaudeMessages.headers(apiKey: key)["anthropic-version"])
        XCTAssertEqual(headers["anthropic-beta"], ClaudeMessages.headers(apiKey: key)["anthropic-beta"])
    }

    func testAKeyCredentialSendsTheKeyHeaderAndNoAuthorization() {
        let headers = ClaudeMessages.headers(.apiKey(key))
        XCTAssertEqual(headers, ClaudeMessages.headers(apiKey: key))
        XCTAssertNil(headers["Authorization"])
    }

    func testACredentialNamesItsSecretForRedaction() {
        XCTAssertEqual(ClaudeCredential.apiKey(key).secret, key)
        XCTAssertEqual(ClaudeCredential.accessToken("token-from-sign-in").secret, "token-from-sign-in")
    }

    func testWithASignInFailuresDoNotTalkAboutAKey() {
        for failure in [ClaudeFailure.badKey, .noCredit, .rateLimited] {
            let words = failure.explanation(signedIn: true)
            XCTAssertFalse(words.lowercased().contains("key"), words)
        }
        XCTAssertTrue(ClaudeFailure.badKey.explanation(signedIn: true).contains("Sign in again"))
        XCTAssertTrue(ClaudeFailure.noCredit.explanation(signedIn: true).contains("credit"))
    }

    func testWithAKeyFailuresReadAsTheyDid() {
        for failure in [ClaudeFailure.badKey, .noCredit, .rateLimited, .overloaded, .refused, .tooLong, .offline] {
            XCTAssertEqual(failure.explanation(signedIn: false), failure.errorDescription)
        }
        XCTAssertEqual(ClaudeFailure.overloaded.explanation(signedIn: true), ClaudeFailure.overloaded.errorDescription)
    }

    func testHeadersTrimSpaceAroundAPastedKey() {
        XCTAssertEqual(ClaudeMessages.headers(apiKey: "  \(key)\n")["x-api-key"], key)
    }

    func testBodyAsksTheModelToStreamALongReplyAtMediumEffort() throws {
        let body = try body()
        XCTAssertEqual(body["model"] as? String, "claude-opus-5-5")
        XCTAssertEqual(body["max_tokens"] as? Int, 64000)
        XCTAssertEqual(body["stream"] as? Bool, true)
        XCTAssertEqual(body["system"] as? String, "You draw.")
        XCTAssertEqual((body["output_config"] as? [String: Any])?["effort"] as? String, "medium")
        XCTAssertEqual(body["fallbacks"] as? String, "default")
    }

    func testBodyAsksForASummaryOfTheThinkingAsItHappens() throws {
        let thinking = try XCTUnwrap(try body()["thinking"] as? [String: String])
        XCTAssertEqual(thinking, ["type": "adaptive", "display": "summarized"])
    }

    func testBodyLeavesOutWhatTheModelRejects() throws {
        let body = try body()
        for rejected in ["temperature", "top_p", "top_k", "tool_choice"] {
            XCTAssertNil(body[rejected], "\(rejected) should not be sent")
        }
    }

    func testBodyCarriesTheTurnsInOrder() throws {
        let body = try body([
            ClaudeTurn(role: .user, text: "Draw a kettle"),
            ClaudeTurn(role: .assistant, text: "<svg></svg>"),
            ClaudeTurn(role: .user, text: "Add a handle"),
        ])
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.map { $0["role"] as? String }, ["user", "assistant", "user"])
        XCTAssertEqual(messages.map { $0["content"] as? String }, ["Draw a kettle", "<svg></svg>", "Add a handle"])
    }

    func testBodyIsTheSameBytesForTheSameRequest() throws {
        let turns = [ClaudeTurn(role: .user, text: "Draw a kettle")]
        XCTAssertEqual(
            try ClaudeMessages.body(system: "You draw.", turns: turns),
            try ClaudeMessages.body(system: "You draw.", turns: turns)
        )
    }

    // MARK: - Stream

    private func stream(_ lines: [String]) -> ClaudeStream {
        var stream = ClaudeStream()
        lines.forEach { stream.consume(line: $0) }
        return stream
    }

    private func thought(_ text: String) -> String {
        #"data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"\#(text)"}}"#
    }

    private func delta(_ text: String) -> String {
        #"data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"\#(text)"}}"#
    }

    func testTextDeltasAddUpInOrder() {
        let stream = stream([
            "event: message_start",
            #"data: {"type":"message_start","message":{"id":"msg_1","type":"message"}}"#,
            "",
            "event: content_block_delta",
            delta("<svg>"),
            delta("</svg>"),
        ])
        XCTAssertEqual(stream.text, "<svg></svg>")
        XCTAssertNil(stream.stopReason)
        XCTAssertFalse(stream.isFinished)
    }

    func testEscapedCharactersInADeltaAreDecoded() {
        XCTAssertEqual(stream([delta(#"<g id=\"pen-1\">\n"#)]).text, "<g id=\"pen-1\">\n")
    }

    func testThinkingPingsAndUnknownEventsAddNoText() {
        let stream = stream([
            #"data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hm"}}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"abc"}}"#,
            #"data: {"type":"ping"}"#,
            #"data: {"type":"something_new","text":"ignored"}"#,
            "data: not json",
            ": comment",
            delta("ok"),
        ])
        XCTAssertEqual(stream.text, "ok")
        XCTAssertNil(stream.failure)
    }

    func testTheThinkingSummaryIsKeptApartFromTheDrawing() {
        let stream = stream([
            #"data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"Plan the lens."}}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":" Then the body."}}"#,
            delta("<svg>"),
        ])
        XCTAssertEqual(stream.thinking, "Plan the lens. Then the body.")
        XCTAssertEqual(stream.text, "<svg>")
    }

    func testNoThoughtBeforeAnyThinkingArrives() {
        XCTAssertNil(ClaudeStream().latestThought)
        XCTAssertNil(stream([delta("<svg>")]).latestThought)
    }

    func testTheLatestThoughtIsTheLastLineSoFar() {
        let stream = stream([thought(#"Plan the lens first.\n\nNow the body outline, with"#)])
        XCTAssertEqual(stream.latestThought, "Now the body outline, with")
    }

    func testTheLatestThoughtDropsHeadingMarks() {
        XCTAssertEqual(stream([thought(#"**Sketching the layout**\n"#)]).latestThought, "Sketching the layout")
        XCTAssertEqual(stream([thought(#"## Choosing pens\n\n   "#)]).latestThought, "Choosing pens")
    }

    func testAVeryLongThoughtKeepsItsEnd() {
        let long = String(repeating: "word ", count: 80) + "end of the thought"
        let shown = try? XCTUnwrap(stream([thought(long)]).latestThought)
        XCTAssertEqual(shown?.count, 160)
        XCTAssertEqual(shown?.hasPrefix("…"), true)
        XCTAssertEqual(shown?.hasSuffix("end of the thought"), true)
    }

    func testAFallbackModelStartsItsThinkingAgain() {
        let stream = stream([
            thought("First model's plan."),
            #"data: {"type":"content_block_start","index":1,"content_block":{"type":"fallback"}}"#,
        ])
        XCTAssertEqual(stream.thinking, "")
        XCTAssertNil(stream.latestThought)
    }

    func testRunningOutWhileStillPlanningIsSaidAsThat() {
        let said = ClaudeFailure.plannedTooLong.explanation(signedIn: false)
        XCTAssertTrue(said.contains("planning"), said)
        XCTAssertTrue(said.contains("Nothing was drawn"), said)
        XCTAssertNotEqual(said, ClaudeFailure.tooLong.explanation(signedIn: false))
        XCTAssertEqual(said, ClaudeFailure.plannedTooLong.explanation(signedIn: true))
    }

    func testTheWaitIsSaidInSecondsThenMinutes() {
        XCTAssertEqual(GenerateWait.elapsed(0), "0 s")
        XCTAssertEqual(GenerateWait.elapsed(59), "59 s")
        XCTAssertEqual(GenerateWait.elapsed(60), "1 min 0 s")
        XCTAssertEqual(GenerateWait.elapsed(205), "3 min 25 s")
        XCTAssertEqual(GenerateWait.elapsed(-4), "0 s")
    }

    func testAStreamIsThinkingUntilItsFirstText() {
        var stream = ClaudeStream()
        XCTAssertFalse(stream.hasStarted)
        stream.consume(line: #"data: {"type":"message_start","message":{"id":"msg_1"}}"#)
        XCTAssertTrue(stream.hasStarted)
        XCTAssertTrue(stream.text.isEmpty)
    }

    func testEndOfTurnIsACompleteReply() {
        let stream = stream([
            delta("<svg></svg>"),
            #"data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":12}}"#,
            #"data: {"type":"message_stop"}"#,
        ])
        XCTAssertEqual(stream.stopReason, "end_turn")
        XCTAssertTrue(stream.isFinished)
        XCTAssertTrue(stream.isComplete)
        XCTAssertNil(stream.failure)
    }

    func testAReplyStoppedAtTheTokenLimitIsNotComplete() {
        let stream = stream([
            delta("<svg><line"),
            #"data: {"type":"message_delta","delta":{"stop_reason":"max_tokens"}}"#,
            #"data: {"type":"message_stop"}"#,
        ])
        XCTAssertTrue(stream.isFinished)
        XCTAssertFalse(stream.isComplete)
        XCTAssertNil(stream.failure)
    }

    func testARefusalIsAFailure() {
        let stream = stream([
            #"data: {"type":"message_delta","delta":{"stop_reason":"refusal","stop_details":{"category":"cyber"}}}"#,
            #"data: {"type":"message_stop"}"#,
        ])
        XCTAssertEqual(stream.failure, .refused)
    }

    func testTextFromBeforeAFallbackIsDropped() {
        let stream = stream([
            delta("<svg><li"),
            #"data: {"type":"content_block_start","index":2,"content_block":{"type":"fallback","model":"claude-opus-4-8"}}"#,
            delta("<svg></svg>"),
        ])
        XCTAssertEqual(stream.text, "<svg></svg>")
    }

    func testAnErrorEventIsAFailure() {
        let stream = stream([
            delta("<svg>"),
            #"data: {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#,
        ])
        XCTAssertEqual(stream.failure, .overloaded)
    }

    // MARK: - Failures

    private func failure(_ status: Int, _ type: String, _ message: String = "No.") -> ClaudeFailure {
        let body = Data(#"{"type":"error","error":{"type":"\#(type)","message":"\#(message)"}}"#.utf8)
        return ClaudeFailure(status: status, body: body, redacting: key)
    }

    func testStatusCodesBecomeFailuresAPersonCanActOn() {
        XCTAssertEqual(failure(401, "authentication_error"), .badKey)
        XCTAssertEqual(failure(402, "billing_error"), .noCredit)
        XCTAssertEqual(failure(429, "rate_limit_error"), .rateLimited)
        XCTAssertEqual(failure(529, "overloaded_error"), .overloaded)
        XCTAssertEqual(failure(413, "request_too_large"), .tooLong)
    }

    func testAnErrorTypeDecidesWhenTheStatusDoesNot() {
        XCTAssertEqual(failure(400, "billing_error"), .noCredit)
        XCTAssertEqual(failure(500, "overloaded_error"), .overloaded)
    }

    func testAnUnknownErrorKeepsTheServersMessage() {
        XCTAssertEqual(failure(400, "invalid_request_error", "max_tokens is too large"), .other("max_tokens is too large"))
    }

    func testABodyThatIsNotJSONStillGivesAFailure() {
        let failure = ClaudeFailure(status: 502, body: Data("<html>Bad gateway</html>".utf8), redacting: key)
        XCTAssertEqual(failure, .other("Anthropic answered with an error (502). Try again."))
    }

    func testAFailureNeverRepeatsTheKey() {
        let failure = failure(400, "invalid_request_error", "bad header x-api-key: \(key) rejected")
        XCTAssertFalse(failure.localizedDescription.contains(key))
        XCTAssertFalse("\(failure)".contains(key))
    }

    func testEveryFailureSaysWhatToDoInPlainWords() {
        let all: [ClaudeFailure] = [.badKey, .noCredit, .rateLimited, .overloaded, .refused, .tooLong, .offline, .other("x")]
        for failure in all {
            XCTAssertFalse(failure.localizedDescription.isEmpty)
            XCTAssertFalse(failure.localizedDescription.contains("ClaudeFailure"))
        }
        XCTAssertTrue(ClaudeFailure.badKey.localizedDescription.contains("key"))
    }
}

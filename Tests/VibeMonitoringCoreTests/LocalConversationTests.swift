import XCTest
@testable import VibeMonitoringCore

final class LocalConversationTests: XCTestCase {
    func testInputIsSeparateFromArgumentsAndAttachmentsAreOptional() {
        var chat = LocalConversation()
        for i in 1...6 { chat.record(question: "issue-\(i)", answer: "reply-\(i)") }
        let plain = chat.request("ask", context: nil, history: false)
        XCTAssertFalse(plain.contains("reply"))
        let context = chat.request("ask", context: "example", history: true)
        XCTAssertFalse(context.contains("reply-2"))
        XCTAssertTrue(context.contains("reply-3"))
        XCTAssertTrue(context.contains("example"))
        for agent in LocalAssistant.allCases {
            XCTAssertFalse(agent.arguments.joined().contains("example"))
        }
        XCTAssertEqual(LocalAssistant.codex.arguments.last, "-")
        XCTAssertTrue(LocalAssistant.codex.arguments.contains("read-only"))
        XCTAssertEqual(LocalAssistant.team.arguments, LocalAssistant.claude.arguments)
    }
}

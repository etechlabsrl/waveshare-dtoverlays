import XCTest
@testable import ClaudeAgentKit

final class SSEParserTests: XCTestCase {

    func testSingleFrame() {
        var parser = SSEParser()
        XCTAssertNil(parser.consume(line: "event: agent.message"))
        XCTAssertNil(parser.consume(line: #"data: {"type":"agent.message"}"#))
        let frame = parser.consume(line: "")
        XCTAssertEqual(frame, SSEFrame(event: "agent.message", data: #"{"type":"agent.message"}"#))
    }

    func testMultiLineDataIsJoined() {
        var parser = SSEParser()
        _ = parser.consume(line: "data: {")
        _ = parser.consume(line: #"data:   "a": 1"#)
        _ = parser.consume(line: "data: }")
        let frame = parser.consume(line: "")
        XCTAssertEqual(frame?.data, "{\n  \"a\": 1\n}")
    }

    func testHeartbeatCommentIsIgnored() {
        var parser = SSEParser()
        XCTAssertNil(parser.consume(line: ": heartbeat"))
        XCTAssertNil(parser.consume(line: ""))
    }

    func testParserResetsBetweenFrames() {
        var parser = SSEParser()
        _ = parser.consume(line: "event: a")
        _ = parser.consume(line: "data: 1")
        _ = parser.consume(line: "")
        _ = parser.consume(line: "data: 2")
        let second = parser.consume(line: "")
        XCTAssertEqual(second, SSEFrame(event: nil, data: "2"))
    }
}

import XCTest
@testable import ClaudeAgentKit

final class SessionEventDecoderTests: XCTestCase {

    private func decode(_ json: String) throws -> AgentEvent {
        try SessionEventDecoder.decode(Data(json.utf8))
    }

    func testAgentMessage() throws {
        let json = #"{"type":"agent.message","id":"sevt_1","content":[{"type":"text","text":"Ciao"}]}"#
        XCTAssertEqual(try decode(json), .message(id: "sevt_1", text: "Ciao"))
    }

    func testIdleCarriesStopReason() throws {
        let json = #"{"type":"session.status_idle","id":"sevt_2","stop_reason":"end_turn"}"#
        XCTAssertEqual(try decode(json), .statusIdle(stopReason: "end_turn"))
    }

    func testDeltaPreview() throws {
        let start = #"{"type":"event_start","event":{"type":"agent.message","id":"sevt_3"}}"#
        XCTAssertEqual(try decode(start), .deltaStart(id: "sevt_3"))

        let delta = #"{"type":"event_delta","event_id":"sevt_3","delta":{"type":"content_delta","index":0,"content":{"type":"text","text":"Ecco"}}}"#
        XCTAssertEqual(try decode(delta), .delta(id: "sevt_3", text: "Ecco"))
    }

    func testUnknownTypeFallsThrough() throws {
        let json = #"{"type":"span.model_request_start","id":"sevt_4"}"#
        XCTAssertEqual(try decode(json), .other(type: "span.model_request_start"))
    }

    func testToolUse() throws {
        let json = #"{"type":"agent.tool_use","id":"sevt_5","name":"bash"}"#
        XCTAssertEqual(try decode(json), .toolUse(name: "bash"))
    }
}

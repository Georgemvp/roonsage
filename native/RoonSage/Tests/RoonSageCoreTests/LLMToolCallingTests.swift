@testable import RoonSageCore
import XCTest

/// The pure parts of tool calling and the chat DJ: request encoding, reply
/// parsing (incl. Mistral's chunked content), history trimming and the loose
/// number parsing the model's arguments need.
final class LLMToolCallingTests: XCTestCase {

    // MARK: Request body

    func testRequestBodyEncodesToolsAndToolTurns() throws {
        let tool = LLMTool(name: "play_tracks", description: "Play.",
                           params: [.init("track_numbers", .integerArray, "Numbers.", required: true),
                                    .init("mode", .string, "Mode.", allowed: ["now", "queue"])])
        let call = LLMToolCall(id: "abc123def", name: "play_tracks", argumentsJSON: #"{"track_numbers":[1,2]}"#)
        let messages: [LLMChatMessage] = [
            .system("sys"), .user("hoi"),
            LLMChatMessage(role: .assistant, content: "", toolCalls: [call]),
            .tool("Sent 2 tracks.", callID: "abc123def")
        ]
        let body = LLMClient.chatRequestBody(messages: messages, tools: [tool], model: "mistral-small-latest",
                                             temperature: 0.3, maxTokens: 512)
        // Must survive JSON encoding (NSNull for the empty assistant content).
        let data = try JSONSerialization.data(withJSONObject: body)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual(json["model"] as? String, "mistral-small-latest")
        XCTAssertEqual(json["tool_choice"] as? String, "auto")
        XCTAssertEqual(json["max_tokens"] as? Int, 512)

        let msgs = try XCTUnwrap(json["messages"] as? [[String: Any]])
        XCTAssertEqual(msgs.map { $0["role"] as? String }, ["system", "user", "assistant", "tool"])
        XCTAssertTrue(msgs[2]["content"] is NSNull)
        let calls = try XCTUnwrap(msgs[2]["tool_calls"] as? [[String: Any]])
        let fn = try XCTUnwrap(calls.first?["function"] as? [String: Any])
        XCTAssertEqual(fn["name"] as? String, "play_tracks")
        XCTAssertEqual(fn["arguments"] as? String, #"{"track_numbers":[1,2]}"#)
        XCTAssertEqual(msgs[3]["tool_call_id"] as? String, "abc123def")

        let tools = try XCTUnwrap(json["tools"] as? [[String: Any]])
        let def = try XCTUnwrap(tools.first?["function"] as? [String: Any])
        let params = try XCTUnwrap(def["parameters"] as? [String: Any])
        XCTAssertEqual(params["required"] as? [String], ["track_numbers"])
        let props = try XCTUnwrap(params["properties"] as? [String: Any])
        let numbers = try XCTUnwrap(props["track_numbers"] as? [String: Any])
        XCTAssertEqual(numbers["type"] as? String, "array")
        XCTAssertEqual((numbers["items"] as? [String: Any])?["type"] as? String, "integer")
        XCTAssertEqual((props["mode"] as? [String: Any])?["enum"] as? [String], ["now", "queue"])
    }

    func testRequestBodyOmitsToolsWhenNone() {
        let body = LLMClient.chatRequestBody(messages: [.user("x")], tools: [], model: "m",
                                             temperature: nil, maxTokens: 0)
        XCTAssertNil(body["tools"])
        XCTAssertNil(body["tool_choice"])
        XCTAssertNil(body["temperature"])
        XCTAssertNil(body["max_tokens"])
    }

    // MARK: Reply parsing

    func testParsesToolCallsWithStringArguments() throws {
        let data = Data(#"""
        {"choices":[{"message":{"role":"assistant","content":"","tool_calls":[
          {"id":"D681PevKs","type":"function","function":{"name":"list_zones","arguments":"{}"}},
          {"id":"x2","type":"function","function":{"name":"set_volume","arguments":"{\"value\":30}"}}
        ]}}]}
        """#.utf8)
        let reply = try LLMClient.parseChatReply(data)
        XCTAssertEqual(reply.text, "")
        XCTAssertEqual(reply.toolCalls.map(\.name), ["list_zones", "set_volume"])
        XCTAssertEqual(reply.toolCalls[0].id, "D681PevKs")
        XCTAssertEqual(reply.toolCalls[1].arguments["value"] as? Int, 30)
    }

    func testParsesObjectArgumentsAndMissingID() throws {
        let data = Data(#"""
        {"choices":[{"message":{"content":null,"tool_calls":[
          {"function":{"name":"control","arguments":{"action":"next"}}}
        ]}}]}
        """#.utf8)
        let reply = try LLMClient.parseChatReply(data)
        XCTAssertEqual(reply.toolCalls.first?.id, "call0")
        XCTAssertEqual(reply.toolCalls.first?.arguments["action"] as? String, "next")
    }

    func testParsesPlainTextReply() throws {
        let data = Data(#"{"choices":[{"message":{"content":"<think>hmm</think>Ik zet jazz op."}}]}"#.utf8)
        let reply = try LLMClient.parseChatReply(data)
        XCTAssertEqual(reply.text, "Ik zet jazz op.")
        XCTAssertTrue(reply.toolCalls.isEmpty)
    }

    func testEmptyReplyIsInvalid() {
        let data = Data(#"{"choices":[{"message":{"content":""}}]}"#.utf8)
        XCTAssertThrowsError(try LLMClient.parseChatReply(data))
    }

    func testMessageTextJoinsMistralTextChunksAndSkipsThinking() {
        let chunks: [[String: Any]] = [
            ["type": "thinking", "thinking": [["type": "text", "text": "reasoning"]]],
            ["type": "text", "text": "Rustige "],
            ["type": "text", "text": "avond"]
        ]
        XCTAssertEqual(LLMClient.messageText(chunks), "Rustige avond")
        XCTAssertEqual(LLMClient.messageText("plain"), "plain")
        XCTAssertNil(LLMClient.messageText(nil))
    }

    func testAnthropicIsRefusedForToolCalling() async {
        do {
            _ = try await LLMClient.shared.chat(messages: [.user("x")], tools: [],
                                                config: LLMConfig(provider: .anthropic, apiKey: "k"))
            XCTFail("expected toolsUnsupported")
        } catch let error as LLMError {
            XCTAssertTrue(error.errorDescription?.contains("Anthropic") ?? false)
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    // MARK: Chat DJ helpers

    func testIntListAcceptsLooseShapes() {
        XCTAssertEqual(ChatDJSession.intList([1, 2, 3]), [1, 2, 3])
        XCTAssertEqual(ChatDJSession.intList(["#4", " 5", "x"]), [4, 5])
        XCTAssertEqual(ChatDJSession.intList(7), [7])
        XCTAssertEqual(ChatDJSession.intList(nil), [])
    }

    func testTrimKeepsWholeTurnsFromAUserMessage() {
        let call = LLMToolCall(id: "c", name: "list_zones", argumentsJSON: "{}")
        let history: [LLMChatMessage] = [
            .user("a"), LLMChatMessage(role: .assistant, content: "A"),
            .user("b"), LLMChatMessage(role: .assistant, content: "", toolCalls: [call]),
            .tool("zones", callID: "c"), LLMChatMessage(role: .assistant, content: "B"),
            .user("c"), LLMChatMessage(role: .assistant, content: "C")
        ]
        let kept = ChatDJSession.trimmed(history, keepingUserTurns: 2)
        XCTAssertEqual(kept.first, LLMChatMessage.user("b"))
        XCTAssertEqual(kept.count, 6)
        XCTAssertEqual(ChatDJSession.trimmed(history, keepingUserTurns: 3), history)
        XCTAssertEqual(ChatDJSession.trimmed(history, keepingUserTurns: 0), [])
    }

    @MainActor
    func testChatDJToolsRequireTheirKeyArguments() {
        let byName = Dictionary(uniqueKeysWithValues: ChatDJSession.tools.map { ($0.name, $0) })
        XCTAssertEqual(Set(byName.keys),
                       ["list_zones", "find_by_mood", "search_library", "play_tracks", "control", "set_volume"])
        XCTAssertEqual(byName["play_tracks"]?.params.filter(\.required).map(\.name), ["track_numbers"])
        XCTAssertEqual(byName["find_by_mood"]?.params.filter(\.required).map(\.name), ["request"])
    }
}

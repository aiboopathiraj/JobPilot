import Foundation

@MainActor
func runChatStreamParserTests(_ runner: TestRunner) async {
    await runner.run("SSE parser emits only delta content and ignores reasoning and usage") {
        var parser = ChatStreamParser()
        let lines = [
            ": OPENROUTER PROCESSING",
            "",
            "event: message",
            "id: 1",
            "retry: 1000",
            #"data: {"id":"gen-1","choices":[{"index":0,"delta":{"role":"assistant","content":""}}]}"#,
            "",
            #"data: {"id":"gen-1","choices":[{"index":0,"delta":{"content":"Hel"}}]}"#,
            "",
            #"data: {"id":"gen-1","choices":[{"index":0,"delta":{"reasoning":"Let me think","reasoning_content":"more","reasoning_details":[{"type":"reasoning.text","text":"detail"}]}}]}"#,
            "",
            #"data: {"id":"gen-1","choices":[{"index":0,"delta":{"content":"lo"},"finish_reason":"stop"}]}"#,
            "",
            #"data: {"id":"gen-1","choices":[],"usage":{"prompt_tokens":10,"completion_tokens":2}}"#,
            "",
            "data: [DONE]",
            "",
            #"data: {"choices":[{"delta":{"content":"after done"}}]}"#,
            ""
        ]

        var events: [ChatStreamParser.Event] = []
        for line in lines {
            events += parser.consume(line: line)
        }
        events += parser.finish()

        runner.expectEqual(events, [.text("Hel"), .text("lo"), .done])
    }

    await runner.run("SSE parser joins multi-line data and flushes on finish") {
        var parser = ChatStreamParser()
        var events = parser.consume(line: #"data: {"choices":[{"delta":"#)
        events += parser.consume(line: #"data: {"content":"joined"}}]}"#)
        runner.expect(events.isEmpty, "events are only emitted on a blank line or finish()")
        events += parser.finish()
        runner.expectEqual(events, [.text("joined")])

        // A stream that ends without a trailing blank line still yields its last event.
        var second = ChatStreamParser()
        let first = second.consume(line: #"data: {"choices":[{"delta":{"content":"tail"}}]}"#)
        runner.expect(first.isEmpty)
        runner.expectEqual(second.finish(), [.text("tail")])
        runner.expectEqual(second.finish(), [], "finish should be idempotent once drained")

        // finish() consumes pending data even without a prior blank line.
        var third = ChatStreamParser()
        let pending = third.consume(line: #"data: {"choices":[{"delta":{"content":"pending"}}]}"#)
        runner.expect(pending.isEmpty)
        let flushed = third.finish()
        runner.expectEqual(flushed, [.text("pending")])
    }

    await runner.run("SSE parser handles array content, null content and empty deltas") {
        var parser = ChatStreamParser()
        var events = parser.consume(
            line: #"data: {"choices":[{"delta":{"content":[{"type":"text","text":"A"},{"type":"text","text":"B"}]}}]}"#
        )
        events += parser.consume(line: "")
        events += parser.consume(line: #"data: {"choices":[{"delta":{"content":null}}]}"#)
        events += parser.consume(line: "")
        events += parser.consume(line: #"data: {"choices":[{"delta":{"role":"assistant"}}]}"#)
        events += parser.consume(line: "")
        events += parser.consume(line: #"data: {"choices":[{"delta":{"content":""}}]}"#)
        events += parser.consume(line: "")
        events += parser.consume(line: #"data: {"choices":[{"delta":{}}]}"#)
        events += parser.consume(line: "")
        runner.expectEqual(events, [.text("AB")])
    }

    await runner.run("SSE parser reports in-stream provider errors and ignores malformed lines") {
        var parser = ChatStreamParser()
        var events = parser.consume(line: ": keepalive")
        events += parser.consume(line: "")
        events += parser.consume(line: "data:")
        events += parser.consume(line: "")
        events += parser.consume(line: "data: not-json")
        events += parser.consume(line: "")
        events += parser.consume(line: #"data: {"choices": [ malformed"#)
        events += parser.consume(line: "")
        events += parser.consume(line: "no-field-separator")
        events += parser.consume(line: "")
        runner.expect(events.isEmpty, "malformed or empty events should be ignored, got \(events)")

        events = parser.consume(line: #"data: {"error":{"message":"Provider returned error","code":502}}"#)
        runner.expect(events.isEmpty, "no event until the blank line")
        events = parser.consume(line: "")
        runner.expectEqual(events, [.failure("Provider returned error")])
    }

    await runner.run("non-stream completion parser reads message content and errors") {
        func events(_ json: String) -> [ChatStreamParser.Event] {
            ChatStreamParser.events(fromCompletionData: Data(json.utf8))
        }

        runner.expectEqual(
            events(#"{"id":"x","choices":[{"index":0,"message":{"role":"assistant","content":"pong"}}]}"#),
            [.text("pong")]
        )
        runner.expectEqual(
            events(#"{"choices":[{"message":{"content":[{"type":"text","text":"A"},{"type":"text","text":"B"}]}}]}"#),
            [.text("AB")]
        )
        runner.expectEqual(
            events(#"{"error":{"message":"Invalid key","type":"authentication_error"}}"#),
            [.failure("Invalid key")]
        )
        runner.expect(events(#"{"choices":[]}"#).isEmpty)
        runner.expect(events(#"{"choices":[{"message":{"content":null}}]}"#).isEmpty)
        runner.expect(events(#"{"choices":[{"message":{"content":""}}]}"#).isEmpty)
        runner.expect(events("not json").isEmpty)
        runner.expect(events("{}").isEmpty)
    }
}

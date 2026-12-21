import Foundation

private final class APIFixtureProtocol: URLProtocol {
    static var responses: [(Int, [String: Any])] = []
    static var requests: [URLRequest] = []
    static var bodies: [Data] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.append(request)
        if let stream = request.httpBodyStream {
            var body = Data(), buffer = [UInt8](repeating: 0, count: 65_536)
            stream.open(); defer { stream.close() }
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { body.append(contentsOf: buffer[..<count]) }
            Self.bodies.append(body)
        } else { Self.bodies.append(request.httpBody ?? Data()) }
        guard !Self.responses.isEmpty else { client?.urlProtocol(self, didFailWithError: AppError.message("Unexpected fixture request")); return }
        let (status, object) = Self.responses.removeFirst()
        let streaming = request.url?.path.hasSuffix(":streamGenerateContent") == true && status == 200
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": streaming ? "text/event-stream" : "application/json"])!, cacheStoragePolicy: .notAllowed)
        let data = try! JSONSerialization.data(withJSONObject: object)
        if streaming { client?.urlProtocol(self, didLoad: Data("data: ".utf8) + data + Data("\n\n".utf8)) }
        else { client?.urlProtocol(self, didLoad: data) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

func apiSelfTest(directory: URL) throws {
    try geminiStreamSelfTest(directory: directory.appendingPathComponent("stream-tests"))
    func check(_ condition: @autoclosure () throws -> Bool, _ text: String) throws {
        guard try condition() else { throw AppError.message("FAIL: " + text) }; print("PASS: " + text)
    }
    func wait(_ condition: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        guard condition() else { throw AppError.message("API fixture timed out") }
    }
    func response(_ provider: Provider, tool: String? = nil, text: String = "Finished") -> [String: Any] {
        switch provider {
        case .gemini:
            let part: [String: Any] = tool.map { ["functionCall": ["id": "call-1", "name": $0, "args": $0 == "shell" ? ["command": "echo must-not-run"] : ["action": "notes_read"]], "thoughtSignature": "opaque-signature"] } ?? ["text": text]
            return ["candidates": [["content": ["role": "model", "parts": [part]], "finishReason": "STOP"]], "usageMetadata": ["promptTokenCount": 123, "cachedContentTokenCount": 100]]
        case .anthropic:
            let part: [String: Any] = tool.map { ["type": "tool_use", "id": "call-1", "name": $0, "input": $0 == "shell" ? ["command": "echo must-not-run"] : ["action": "notes_read"]] } ?? ["type": "text", "text": text]
            return ["content": [["type": "thinking", "thinking": "", "signature": "bound-thinking"], part], "stop_reason": tool == nil ? "end_turn" : "tool_use", "usage": ["input_tokens": 20, "cache_read_input_tokens": 100, "cache_creation_input_tokens": 3]]
        default:
            let message: [String: Any] = tool.map { ["role": "assistant", "tool_calls": [["id": "call-1", "type": "function", "function": ["name": $0, "arguments": $0 == "shell" ? "{\"command\":\"echo must-not-run\"}" : "{\"action\":\"notes_read\"}"]]]] } ?? ["role": "assistant", "content": text]
            return ["choices": [["message": message, "finish_reason": tool == nil ? "stop" : "tool_calls"]], "usage": ["prompt_tokens": 123, "prompt_tokens_details": ["cached_tokens": 100]]]
        }
    }
    try check(APIUsage(input: 200, cached: 150, output: 5).summary(requests: 2) == "Latest turn · 2 requests\nInput 200 · 75% cached\nOutput 5", "Turn usage summary shows requests, cached share and output")
    let clipped = APIWire.clipped("START" + String(repeating: "x", count: 50_000) + "END")
    try check(clipped.count < 16_200 && clipped.hasPrefix("START") && clipped.hasSuffix("END") && APIWire.clipped("short") == "short", "Long command output keeps its start and end")
    for provider in [Provider.gemini, .openai, .anthropic] {
        let image = ["url": "data:image/png;base64,QUJD"]
        let history = try (1...3).flatMap { [try APIWire.user([["text": "Turn \($0)"], image], provider: provider), ["role": provider == .gemini ? "model" : "assistant", "content": "ok"]] }
        let encoded = try APIWire.withoutOldImages(history, provider: provider).map { String(decoding: try APIWire.encode($0), as: UTF8.self) }
        let kept = encoded.filter { $0.contains("QUJD") }.count
        try check(encoded.count == 6 && kept == (provider == .anthropic ? 3 : 2) && encoded[0].contains("Turn 1"), "\(provider.title): only older images are dropped, and never on Anthropic")
    }
    let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [APIFixtureProtocol.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    for provider in [Provider.gemini, .openai, .anthropic] {
        APIFixtureProtocol.responses = []; APIFixtureProtocol.requests = []; APIFixtureProtocol.bodies = []
        let agent = try APIAgent(provider: provider, key: "fixture-key", directory: directory, session: session)
        var thread = "", finished = false, failure: Error?, calls = 0, turn = "", final = ""
        agent.event = { method, params in
            if method == "turn/started" { turn = (params["turn"] as? [String: Any])?["id"] as? String ?? "" }
            if method == "item/completed", let item = params["item"] as? [String: Any], item["type"] as? String == "agentMessage" { final = item["text"] as? String ?? "" }
            if method == "turn/completed" {
                finished = true
                if let error = (params["turn"] as? [String: Any])?["error"] as? [String: Any] { failure = AppError.message(error["message"] as? String ?? "Turn failed") }
            }
        }
        agent.request = { id, method, _ in
            calls += 1
            if method == "item/tool/call" { agent.reply(id, ["success": true, "contentItems": [["type": "inputText", "text": "Fixture notes"]]]) }
            else { agent.reply(id, ["decision": "decline"]) }
        }
        agent.call("thread/start", ["model": "fixture-model", "dynamicTools": NativeTools.definitions, "cwd": directory.path]) { result in
            do { thread = (try result.get()["thread"] as? [String: Any])?["id"] as? String ?? "" } catch { failure = error }
        }
        if let failure = failure { throw failure }
        APIFixtureProtocol.responses = [(200, response(provider, tool: "notadot")), (200, response(provider))]
        agent.call("turn/start", ["threadId": thread, "input": [["text": "Read notes"]]]) { if case .failure(let error) = $0 { failure = error } }
        try wait { finished || failure != nil }; if let failure = failure { throw failure }
        try check(calls == 1 && final == "Finished" && APIFixtureProtocol.requests.count == 2, "\(provider.title): native tool loop completes")
        let bodies = try APIFixtureProtocol.bodies.map { try JSONSerialization.jsonObject(with: $0) as? [String: Any] ?? [:] }
        let historyKey = provider == .gemini ? "contents" : "messages"
        let first = bodies[0][historyKey] as? [[String: Any]] ?? [], second = bodies[1][historyKey] as? [[String: Any]] ?? []
        func fixed(_ body: [String: Any]) -> NSDictionary { body.filter { $0.key != historyKey } as NSDictionary }
        try check(!first.isEmpty && second.count > first.count && Array(second.prefix(first.count)) as NSArray == first as NSArray && fixed(bodies[0]) == fixed(bodies[1]), "\(provider.title): follow-up requests only append to the prompt")
        try check(try zip(bodies, APIFixtureProtocol.bodies).allSatisfy { try APIWire.encode($0) == $1 }, "\(provider.title): request bytes are reproducible")
        if provider == .anthropic {
            let system = bodies[0]["system"] as? [[String: Any]] ?? []
            try check(system.last?["cache_control"] != nil && bodies[0]["cache_control"] != nil, "Anthropic: tools, system and history request caching")
        }
        let usageLog = try String(contentsOf: directory.appendingPathComponent("api-usage.log"))
        try check(usageLog.contains("\(provider.rawValue) fixture-model reply input=123 cached=100"), "\(provider.title): cached tokens are logged")
        let file = directory.appendingPathComponent("api-threads/\(provider.rawValue)/\(thread).json")
        let saved = try String(contentsOf: file)
        try check(saved.contains("Fixture notes") && !saved.contains("fixture-key"), "\(provider.title): tool result persists without credentials")
        if provider == .gemini { try check(saved.contains("opaque-signature"), "Gemini thought signatures survive persistence") }
        finished = false
        APIFixtureProtocol.responses = [(200, response(provider, tool: "shell")), (200, response(provider, text: "Respecting denial"))]
        agent.call("turn/start", ["threadId": thread, "input": [["text": "Run command"]]]) { if case .failure(let error) = $0 { failure = error } }
        try wait { finished || failure != nil }; if let failure = failure { throw failure }
        try check(final == "Respecting denial" && (try String(contentsOf: file)).contains("User declined"), "\(provider.title): denied command returns a tool error")
        // Cancel while a native result is pending, then deliver a late callback.
        finished = false; var pendingID: Any?
        agent.request = { id, _, _ in pendingID = id }
        APIFixtureProtocol.responses = [(200, response(provider, tool: "notadot"))]
        agent.call("turn/start", ["threadId": thread, "input": [["text": "Pending action"]]]) { _ in }
        try wait { pendingID != nil }
        agent.call("turn/interrupt", ["threadId": thread, "turnId": turn]) { if case .failure(let error) = $0 { failure = error } }
        agent.reply(pendingID!, ["success": true, "contentItems": [["text": "late result"]]])
        try check(finished && !(try String(contentsOf: file)).contains("late result"), "\(provider.title): stop rejects late tool callbacks")
        agent.stop()
        let resumed = try APIAgent(provider: provider, key: "fixture-key", directory: directory, session: session)
        resumed.call("thread/resume", ["threadId": thread, "model": "fixture-model"]) { if case .failure(let error) = $0 { failure = error } }
        if let failure = failure { throw failure }
        try check((try String(contentsOf: file)).contains("Interrupted"), "\(provider.title): interrupted tools recover without replay")
        finished = false
        resumed.event = { method, _ in if method == "turn/completed" { finished = true } }
        APIFixtureProtocol.responses = [(200, response(provider, text: "Summary of decisions"))]
        resumed.call("thread/compact/start", ["threadId": thread]) { if case .failure(let error) = $0 { failure = error } }
        try wait { finished || failure != nil }; if let failure = failure { throw failure }
        try check((try String(contentsOf: file)).contains("Previous conversation summary"), "\(provider.title): compaction persists a summary")
        if provider == .anthropic {
            let sent = APIFixtureProtocol.bodies.map { String(decoding: $0, as: UTF8.self) }
            try check(sent[1].contains("bound-thinking") && !sent.last!.contains("bound-thinking") && !(try String(contentsOf: file)).contains("bound-thinking"), "Anthropic: thinking is returned intact in a turn and left out by compaction")
        }
        // A configured threshold, rather than the old global 96k value, triggers automatic compaction.
        resumed.call("thread/resume", ["threadId": thread, "model": "fixture-model", "config": ["model_auto_compact_token_limit": 100]]) { if case .failure(let error) = $0 { failure = error } }
        finished = false
        APIFixtureProtocol.responses = [(200, response(provider, text: "First reply"))]
        resumed.call("turn/start", ["threadId": thread, "input": [["text": "One more turn"]]]) { if case .failure(let error) = $0 { failure = error } }
        try wait { finished || failure != nil }; if let failure = failure { throw failure }
        let before = APIFixtureProtocol.requests.count
        finished = false
        APIFixtureProtocol.responses = [(200, response(provider, text: "Automatic summary")), (200, response(provider, text: "Reply after summary"))]
        resumed.call("turn/start", ["threadId": thread, "input": [["text": "Continue after threshold"]]]) { if case .failure(let error) = $0 { failure = error } }
        try wait { finished || failure != nil }; if let failure = failure { throw failure }
        try check(APIFixtureProtocol.requests.count == before + 2 && (try String(contentsOf: file)).contains("Automatic summary"), "\(provider.title): configured per-model threshold triggers automatic compaction")
        var stopMessage = ""; finished = false
        resumed.event = { method, params in
            guard method == "turn/completed" else { return }
            stopMessage = ((params["turn"] as? [String: Any])?["error"] as? [String: Any])?["message"] as? String ?? ""; finished = true
        }
        if provider == .anthropic {
            resumed.call("thread/resume", ["threadId": thread, "model": "fixture-model"]) { if case .failure(let error) = $0 { failure = error } }
            let same = try String(contentsOf: file).contains("bound-thinking")
            resumed.call("thread/resume", ["threadId": thread, "model": "fixture-model", "developerInstructions": "Changed"]) { if case .failure(let error) = $0 { failure = error } }
            try check(same && !(try String(contentsOf: file)).contains("bound-thinking"), "Anthropic: resuming keeps thinking unless the instructions or tools changed")
        }
        resumed.request = { id, _, _ in resumed.reply(id, ["success": true, "contentItems": [["type": "inputText", "text": "Again"]]]) }
        resumed.call("thread/resume", ["threadId": thread, "model": "fixture-model"]) { if case .failure(let error) = $0 { failure = error } }
        let beforeLoop = APIFixtureProtocol.requests.count
        APIFixtureProtocol.responses = Array(repeating: (200, response(provider, tool: "shell")), count: APIAgent.maxRequests + 1)
        resumed.call("turn/start", ["threadId": thread, "input": [["text": "Loop"]]]) { if case .failure(let error) = $0 { failure = error } }
        try wait { finished || failure != nil }; if let failure = failure { throw failure }
        try check(APIFixtureProtocol.requests.count == beforeLoop + APIAgent.maxRequests && stopMessage.contains("Stopped after"), "\(provider.title): a runaway tool loop stops at the request limit")
        resumed.stop()
    }
    var commandDone = false, commandOutput = "", commandStatus: Int32 = -1
    let command = try LocalCommand(command: "printf notadot-command-fixture", cwd: directory.path) { text, status in
        commandOutput = text; commandStatus = status; commandDone = true
    }
    try wait { commandDone }
    try check(commandOutput.contains("notadot-command-fixture") && commandStatus == 0, "Approved local commands return output and status")
    withExtendedLifetime(command) {}
    commandDone = false
    let stopped = try LocalCommand(command: "sleep 30", cwd: directory.path) { _, status in commandStatus = status; commandDone = true }
    // Allow setsid to establish the child process group before testing Stop.
    RunLoop.current.run(until: Date().addingTimeInterval(0.1)); stopped.stop()
    try wait { commandDone }
    try check(commandStatus != 0, "Stop terminates the owned shell process group")
    let store = try Store(directory: directory.appendingPathComponent("storage"))
    store.session.messages = [Message(role: "you", text: "Gemini history")]; try store.saveSession()
    var settings = store.settings; settings.provider = .openai
    try store.switchProvider(to: settings)
    try check(store.session.messages.isEmpty, "Switching API providers isolates conversations")
    settings.provider = .gemini; try store.switchProvider(to: settings)
    try check(store.session.messages.first?.text == "Gemini history", "Switching back restores saved conversation")
    store.settings.compactionLimits["gemini:model-a"] = 32_000
    store.settings.compactionLimits["gemini:model-b"] = 200_000
    store.settings.compactionLimits["openai:model-a"] = 64_000
    try store.saveSettings()
    let limits = try Store(directory: store.directory).settings
    try check(limits.compactionLimit(for: "model-a") == 32_000 && limits.compactionLimit(for: "model-b") == 200_000, "Compaction thresholds persist separately for each provider/model")
    try check(limits.compactionLimit(for: "new-model") == 40_000, "New API models compact at 40,000 tokens")
    let native = NativeTools(store: store, runtimes: RuntimeManager(directory: store.directory))
    var rejectedJob = false
    native.performAsync(["action": "job_start", "task": "Do not start this"]) { if case .failure = $0 { rejectedJob = true } }
    try check(rejectedJob, "Legacy job tool calls are rejected after delegation is removed")
    let old = try JSONDecoder().decode(Settings.self, from: Data("{}".utf8))
    try check(old.provider == .codex, "Existing settings retain the Codex backend")
    try check(old.compactionLimit(for: "any") == 96_000, "Codex keeps its 96,000 compaction default")
    var result: Result<[String: Any], Error>?
    APIFixtureProtocol.responses = [(401, ["error": ["message": "Invalid fixture-key"]])]
    let transport = APITransport(provider: .openai, key: "fixture-key", session: session)
    transport.send("models") { result = $0 }
    try wait { result != nil }
    if case .failure(let error) = result! { try check(!error.localizedDescription.contains("fixture-key"), "API failures redact the credential") }
    else { throw AppError.message("Expected authentication failure") }
}

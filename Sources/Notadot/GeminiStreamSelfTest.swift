import Foundation

private final class DelayedGeminiFixture: URLProtocol {
    static var chunks: [Data] = []
    static var resume: (() -> Void)?
    static var status = 200
    private var stopped = false
    private let lock = NSLock()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let chunks = Self.chunks
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil, headerFields: ["Content-Type": Self.status == 200 ? "text/event-stream" : "application/json"])!, cacheStoragePolicy: .notAllowed)
        if let first = chunks.first { client?.urlProtocol(self, didLoad: first) }
        Self.resume = { [weak self] in
            guard let self = self else { return }
            self.lock.lock(); let stopped = self.stopped; self.lock.unlock()
            guard !stopped else { return }
            for data in chunks.dropFirst() { self.client?.urlProtocol(self, didLoad: data) }
            self.client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() { lock.lock(); stopped = true; lock.unlock() }
}

func geminiStreamSelfTest(directory: URL) throws {
    func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw AppError.message("FAIL: " + message) }; print("PASS: " + message)
    }
    func wait(_ condition: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        guard condition() else { throw AppError.message("Streaming fixture timed out") }
    }
    func frame(_ parts: [[String: Any]], finish: Bool = false) throws -> Data {
        var candidate: [String: Any] = ["index": 0, "content": ["role": "model", "parts": parts]]
        if finish { candidate["finishReason"] = "STOP" }
        let data = try JSONSerialization.data(withJSONObject: ["candidates": [candidate], "usageMetadata": ["promptTokenCount": 17]])
        return Data("data: ".utf8) + data + Data("\r\n\r\n".utf8)
    }
    var parser = SSEDecoder(), events: [String] = []
    let wire = Data(": keepalive\r\ndata: {\"text\":\r\ndata: \"Héllo 👋\"}\r\n\r\n".utf8)
    for byte in wire { try parser.feed(Data([byte])) { events.append($0) } }
    try parser.feed(Data(), final: true) { events.append($0) }
    try check(events == ["{\"text\":\n\"Héllo 👋\"}"], "SSE framing handles split UTF-8, CRLF, comments and multiline data")
    var incomplete = SSEDecoder(), failed = false
    do { try incomplete.feed(Data("data: {\"text\":\"partial".utf8), final: true) { _ in } } catch { failed = true }
    try check(failed, "Truncated SSE events are rejected")

    let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [DelayedGeminiFixture.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel(); DelayedGeminiFixture.resume = nil }
    let transport = APITransport(provider: .gemini, key: "fixture-stream-key", session: session)
    var received = "", result: Result<[String: Any], Error>?
    DelayedGeminiFixture.chunks = [try frame([["text": "Hidden thought fixture", "thought": true], ["text": "Visible before completion"]]), try frame([["text": "", "thoughtSignature": "keep-this-signature"]], finish: true)]
    DelayedGeminiFixture.resume = nil
    transport.generate(model: "fixture", body: [:], delta: { received += $0 }) { result = $0 }
    try wait { !received.isEmpty && DelayedGeminiFixture.resume != nil }
    try check(result == nil && received == "Visible before completion", "Gemini text reaches the caller before the HTTP response finishes")
    DelayedGeminiFixture.resume?(); try wait { result != nil }
    let parsed = try APIWire.parse(result!.get(), provider: .gemini)
    let parts = parsed.message["parts"] as? [[String: Any]] ?? []
    try check(parsed.text == received && parts.last?["thoughtSignature"] as? String == "keep-this-signature", "Streaming hides thought text, preserves empty signed parts and produces one complete answer")

    result = nil; received = ""; DelayedGeminiFixture.resume = nil
    DelayedGeminiFixture.chunks = [try frame([["text": "Partial"]])]
    transport.generate(model: "fixture", body: [:], delta: { received += $0 }) { result = $0 }
    try wait { !received.isEmpty && DelayedGeminiFixture.resume != nil }
    DelayedGeminiFixture.resume?(); try wait { result != nil }
    if case .failure = result! { print("PASS: Missing Gemini finish marker fails instead of accepting a partial answer") }
    else { throw AppError.message("FAIL: Truncated Gemini response succeeded") }

    result = nil; received = ""; DelayedGeminiFixture.resume = nil
    DelayedGeminiFixture.chunks = [try frame([["text": "Before cancellation"]]), try frame([["text": "Must not appear"]], finish: true)]
    let task = transport.generate(model: "fixture", body: [:], delta: { received += $0 }) { result = $0 }
    try wait { !received.isEmpty && DelayedGeminiFixture.resume != nil }
    task?.cancel(); try wait { result != nil }; DelayedGeminiFixture.resume?()
    try check(received == "Before cancellation", "Cancelling a Gemini stream stops late deltas")
    if case .failure = result! {} else { throw AppError.message("FAIL: Cancelled stream succeeded") }

    result = nil; DelayedGeminiFixture.resume = nil; DelayedGeminiFixture.status = 401
    DelayedGeminiFixture.chunks = [Data("{\"error\":{\"message\":\"Invalid fixture-stream-key\"}}".utf8)]
    transport.generate(model: "fixture", body: [:], delta: { _ in }) { result = $0 }
    try wait { DelayedGeminiFixture.resume != nil }; DelayedGeminiFixture.resume?(); try wait { result != nil }
    if case .failure(let error) = result! { try check(!error.localizedDescription.contains("fixture-stream-key"), "Streaming HTTP errors redact API keys") }
    else { throw AppError.message("FAIL: Streaming authentication error succeeded") }
    DelayedGeminiFixture.status = 200

    let agent = try APIAgent(provider: .gemini, key: "fixture-stream-key", directory: directory, session: session)
    var thread = "", turn = "", toolCalls = 0, failure: Error?, finished = false, text = ""
    agent.call("thread/start", ["model": "fixture", "dynamicTools": NativeTools.definitions]) {
        do { thread = (try $0.get()["thread"] as? [String: Any])?["id"] as? String ?? "" } catch { failure = error }
    }
    if let failure = failure { throw failure }
    agent.event = { method, params in
        if method == "turn/started" { turn = (params["turn"] as? [String: Any])?["id"] as? String ?? "" }
        if method == "item/agentMessage/delta" { text += params["delta"] as? String ?? "" }
        if method == "turn/completed" { finished = true }
    }
    agent.request = { _, _, _ in toolCalls += 1 }
    DelayedGeminiFixture.resume = nil
    let call: [String: Any] = ["functionCall": ["name": "notadot", "args": ["action": "notes_read"]], "thoughtSignature": "tool-signature"]
    DelayedGeminiFixture.chunks = [try frame([["text": "Checking notes"], call]), try frame([], finish: true)]
    agent.call("turn/start", ["threadId": thread, "input": [["text": "Read notes"]]]) { if case .failure(let error) = $0 { failure = error } }
    try wait { !text.isEmpty && DelayedGeminiFixture.resume != nil }
    try check(toolCalls == 0, "Tools are not executed from incomplete Gemini streams")
    DelayedGeminiFixture.resume?(); try wait { toolCalls == 1 || failure != nil }
    if let failure = failure { throw failure }
    try check(toolCalls == 1 && !finished, "Complete Gemini tool calls execute only after the final stream event")
    agent.call("turn/interrupt", ["threadId": thread, "turnId": turn]) { _ in }
    agent.stop()
}

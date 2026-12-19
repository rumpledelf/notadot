import Foundation

/// Frames SSE as bytes first, so a network packet may split a UTF-8 character or CRLF.
struct SSEDecoder {
    private var buffer = Data()
    private var lines: [String] = []
    mutating func feed(_ data: Data, final: Bool = false, event: (String) throws -> Void) throws {
        buffer.append(data)
        while let end = buffer.firstIndex(where: { $0 == 10 || $0 == 13 }) {
            let next = buffer.index(after: end)
            if buffer[end] == 13 && next == buffer.endIndex && !final { break }
            let consumed = buffer[end] == 13 && next < buffer.endIndex && buffer[next] == 10 ? buffer.index(after: next) : next
            guard let line = String(data: buffer[..<end], encoding: .utf8) else { throw AppError.message("The response stream contains invalid UTF-8.") }
            buffer.removeSubrange(..<consumed)
            if line.isEmpty {
                if !lines.isEmpty { let value = lines.joined(separator: "\n"); lines.removeAll(); try event(value) }
            } else if line.hasPrefix("data:") {
                let value = String(line.dropFirst(5)); lines.append(value.hasPrefix(" ") ? String(value.dropFirst()) : value)
            } else if line == "data" { lines.append("") }
        }
        if final && (!buffer.isEmpty || !lines.isEmpty) { throw AppError.message("The response stream ended in the middle of an event. Please try again.") }
    }
}

struct GeminiStreamAccumulator {
    private var parts: [[String: Any]] = []
    private var usage: [String: Any] = [:]
    private var finishReason: String?
    mutating func append(_ object: [String: Any]) throws -> String {
        if let error = object["error"] as? [String: Any] { throw AppError.message(error["message"] as? String ?? "Gemini stream failed.") }
        if let metadata = object["usageMetadata"] as? [String: Any] { usage.merge(metadata) { _, new in new } }
        if let feedback = object["promptFeedback"] as? [String: Any], let reason = feedback["blockReason"] as? String {
            throw AppError.message("Gemini blocked the request (\(reason)).")
        }
        guard let candidate = (object["candidates"] as? [[String: Any]])?.first else { return "" }
        if let index = candidate["index"] as? Int, index != 0 { return "" }
        if let reason = candidate["finishReason"] as? String { finishReason = reason }
        let chunk = (candidate["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
        // Keep each original part, including empty text with a signature. Do not merge signatures.
        parts += chunk
        return chunk.filter { $0["thought"] as? Bool != true }.compactMap { $0["text"] as? String }.joined()
    }
    func complete() throws -> [String: Any] {
        guard let finishReason = finishReason else { throw AppError.message("Gemini's response was interrupted before completion. No pending tools were executed.") }
        return ["candidates": [["content": ["role": "model", "parts": parts], "finishReason": finishReason]], "usageMetadata": usage]
    }
}

/// URLSession retains its delegate until invalidation; each stream owns and tears down its session.
final class GeminiStreamRequest: NSObject, URLSessionDataDelegate {
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var decoder = SSEDecoder()
    private var accumulator = GeminiStreamAccumulator()
    private var httpStatus = 0
    private var errorBody = Data()
    private let key: String
    private var completion: ((Result<[String: Any], Error>) -> Void)?
    private let delta: (String) -> Void
    init(key: String, delta: @escaping (String) -> Void, completion: @escaping (Result<[String: Any], Error>) -> Void) {
        self.key = key; self.delta = delta; self.completion = completion
    }
    func start(_ request: URLRequest, configuration: URLSessionConfiguration) -> URLSessionDataTask {
        configuration.timeoutIntervalForResource = 180
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
        self.session = session
        let task = session.dataTask(with: request); self.task = task; task.resume(); return task
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel); finish(.failure(AppError.message("No HTTP response from Gemini."))); return
        }
        httpStatus = http.statusCode
        if (200..<300).contains(httpStatus) && http.mimeType?.lowercased() != "text/event-stream" {
            completionHandler(.cancel); finish(.failure(AppError.message("Gemini did not return the requested event stream."))); return
        }
        completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard completion != nil else { return }
        if !(200..<300).contains(httpStatus) { errorBody.append(data.prefix(max(0, 65_536 - errorBody.count))); return }
        do { try receive(data) } catch { task?.cancel(); finish(.failure(error)) }
    }
    private func receive(_ data: Data, final: Bool = false) throws {
        // Work on a local decoder to avoid overlapping Swift access while updating the accumulator.
        var decoder = self.decoder
        defer { self.decoder = decoder }
        try decoder.feed(data, final: final) { value in
            if value == "[DONE]" { return }
            guard let data = value.data(using: .utf8), let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw AppError.message("Gemini returned an invalid stream event.") }
            let text = try self.accumulator.append(object)
            if !text.isEmpty { self.delta(text) }
        }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard completion != nil else { return }
        do {
            if let error = error { throw error }
            guard (200..<300).contains(httpStatus) else {
                let object = (try? JSONSerialization.jsonObject(with: errorBody)) as? [String: Any]
                let detail = (object?["error"] as? [String: Any])?["message"] as? String ?? "Request failed."
                throw AppError.message("Google Gemini HTTP \(httpStatus): " + String(detail.replacingOccurrences(of: key, with: "[redacted]").prefix(800)))
            }
            try receive(Data(), final: true)
            finish(.success(try accumulator.complete()))
        } catch { finish(.failure(error)) }
    }
    private func finish(_ result: Result<[String: Any], Error>) {
        guard let done = completion else { return }; completion = nil
        task = nil; session?.finishTasksAndInvalidate(); session = nil
        switch result {
        case .success: done(result)
        case .failure(let error): done(.failure(AppError.message(error.localizedDescription.replacingOccurrences(of: key, with: "[redacted]"))))
        }
    }
}

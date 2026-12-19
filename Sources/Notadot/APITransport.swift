import Foundation

final class APITransport {
    let provider: Provider
    private let key: String
    private let session: URLSession
    init(provider: Provider, key: String, session: URLSession = .shared) { self.provider = provider; self.key = key; self.session = session }
    private func makeRequest(_ path: String, body: [String: Any]?) throws -> URLRequest {
        guard let url = URL(string: provider.baseURL + path) else { throw AppError.message("Invalid API URL.") }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 180)
        request.httpMethod = body == nil ? "GET" : "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        switch provider {
        case .gemini: request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        case .anthropic: request.setValue(key, forHTTPHeaderField: "x-api-key"); request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        default: request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        }
        if let body = body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        return request
    }
    @discardableResult func generate(model: String, body: [String: Any], delta: @escaping (String) -> Void, completion: @escaping (Result<[String: Any], Error>) -> Void) -> URLSessionDataTask? {
        guard provider == .gemini else { return send(provider == .anthropic ? "messages" : "chat/completions", body: body, completion: completion) }
        do {
            var request = try makeRequest("models/" + model + ":streamGenerateContent?alt=sse", body: body)
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            return GeminiStreamRequest(key: key, delta: delta, completion: completion).start(request, configuration: session.configuration)
        } catch { DispatchQueue.main.async { completion(.failure(error)) }; return nil }
    }
    @discardableResult func send(_ path: String, body: [String: Any]? = nil, completion: @escaping (Result<[String: Any], Error>) -> Void) -> URLSessionDataTask? {
        do {
            let request = try makeRequest(path, body: body)
            let task = session.dataTask(with: request) { [key, provider] data, response, error in
                let result: Result<[String: Any], Error>
                do {
                    if let error = error { throw error }
                    guard let http = response as? HTTPURLResponse else { throw AppError.message("No response from \(provider.title).") }
                    let object = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
                    guard (200..<300).contains(http.statusCode) else {
                        let detail = (object["error"] as? [String: Any])?["message"] as? String ?? "Request failed."
                        throw AppError.message("\(provider.title) HTTP \(http.statusCode): " + String(detail.replacingOccurrences(of: key, with: "[redacted]").prefix(800)))
                    }
                    guard !object.isEmpty else { throw AppError.message("The provider returned invalid JSON.") }
                    result = .success(object)
                } catch { result = .failure(error) }
                DispatchQueue.main.async { completion(result) }
            }
            task.resume(); return task
        } catch { DispatchQueue.main.async { completion(.failure(error)) }; return nil }
    }
    func models(completion: @escaping (Result<[(id: String, name: String)], Error>) -> Void) {
        func page(_ path: String, _ accumulated: [(id: String, name: String)]) {
            send(path) { result in
                do {
                    let object = try result.get()
                    let rows = object[self.provider == .gemini ? "models" : "data"] as? [[String: Any]] ?? []
                    let list = accumulated + rows.compactMap { row -> (id: String, name: String)? in
                        if self.provider == .gemini && !(row["supportedGenerationMethods"] as? [String] ?? []).contains("generateContent") { return nil }
                        guard let raw = row[self.provider == .gemini ? "name" : "id"] as? String else { return nil }
                        let id = raw.hasPrefix("models/") ? String(raw.dropFirst(7)) : raw
                        // OpenAI's catalog also contains audio, image, embedding, and legacy models.
                        if self.provider == .openai && !(id.hasPrefix("gpt-") || id.hasPrefix("o1") || id.hasPrefix("o3") || id.hasPrefix("o4")) { return nil }
                        if self.provider == .openai && ["audio", "realtime", "transcribe", "tts", "image", "codex"].contains(where: { id.contains($0) }) { return nil }
                        return (id, row["displayName"] as? String ?? row["display_name"] as? String ?? id)
                    }
                    if let token = object["nextPageToken"] as? String, let encoded = token.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) { page("models?pageSize=100&pageToken=" + encoded, list) }
                    else if object["has_more"] as? Bool == true, let last = object["last_id"] as? String, let encoded = last.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) { page("models?limit=100&after_id=" + encoded, list) }
                    else { completion(.success(list.sorted { $0.id < $1.id })) }
                } catch { completion(.failure(error)) }
            }
        }
        page("models", [])
    }
}

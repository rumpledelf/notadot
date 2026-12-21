import Foundation

struct APICall {
    var id: String
    var name: String
    var arguments: [String: Any]
    var raw: [String: Any]
}
struct APIReply {
    var message: [String: Any]
    var text: String
    var calls: [APICall]
    var tokens: Int
    var usage = APIUsage()
}
/// Input includes cached and cacheWrite tokens, whichever way the provider reports them.
struct APIUsage {
    var input = 0, cached = 0, cacheWrite = 0, output = 0
}

/// Provider-specific encoding stays here; histories retain original signatures and tool IDs.
enum APIWire {
    /// Providers cache by exact prefix. Sorted keys keep repeated content byte-identical, including after a relaunch.
    static func encode(_ body: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) }
    static func image(_ url: String) throws -> (String, String) {
        guard url.hasPrefix("data:"), let comma = url.firstIndex(of: ","), url[..<comma].hasSuffix(";base64"),
              Data(base64Encoded: String(url[url.index(after: comma)...])) != nil else { throw AppError.message("Only base64 image attachments are supported.") }
        return (String(url[url.index(url.startIndex, offsetBy: 5)..<comma].dropLast(7)), String(url[url.index(after: comma)...]))
    }
    static func user(_ inputs: [[String: Any]], provider: Provider) throws -> [String: Any] {
        var parts: [[String: Any]] = []
        for input in inputs {
            if let text = input["text"] as? String {
                parts.append(provider == .gemini ? ["text": text] : ["type": "text", "text": text])
            } else if let url = input["url"] as? String ?? input["imageUrl"] as? String {
                let (mime, data) = try image(url)
                switch provider {
                case .gemini: parts.append(["inlineData": ["mimeType": mime, "data": data]])
                case .anthropic: parts.append(["type": "image", "source": ["type": "base64", "media_type": mime, "data": data]])
                default: parts.append(["type": "image_url", "image_url": ["url": url]])
                }
            }
        }
        guard !parts.isEmpty else { throw AppError.message("The message is empty.") }
        return ["role": "user", provider == .gemini ? "parts" : "content": parts]
    }
    static func body(provider: Provider, model: String, system: String, history: [[String: Any]], tools: [[String: Any]], cache: Bool = false) -> [String: Any] {
        switch provider {
        case .gemini:
            var body: [String: Any] = ["contents": history, "systemInstruction": ["parts": [["text": system]]]]
            if !tools.isEmpty { body["tools"] = [["functionDeclarations": tools.map { ["name": $0["name"]!, "description": $0["description"]!, "parametersJsonSchema": $0["inputSchema"]!] }]] }
            return body
        case .anthropic:
            var body: [String: Any] = ["model": model, "max_tokens": 8192, "system": system, "messages": history]
            if !tools.isEmpty { body["tools"] = tools.map { ["name": $0["name"]!, "description": $0["description"]!, "input_schema": $0["inputSchema"]!] } }
            if cache {
                // One breakpoint covers tools and system; the top-level one follows the end of the history.
                // Gemini and OpenAI cache stable prefixes without being asked.
                let ephemeral = ["type": "ephemeral"]
                body["system"] = [["type": "text", "text": system, "cache_control": ephemeral]]
                body["cache_control"] = ephemeral
            }
            return body
        default:
            var body: [String: Any] = ["model": model, "messages": [["role": "system", "content": system]] + history]
            if !tools.isEmpty { body["tools"] = tools.map { ["type": "function", "function": ["name": $0["name"]!, "description": $0["description"]!, "parameters": $0["inputSchema"]!]] } }
            return body
        }
    }
    static func parse(_ object: [String: Any], provider: Provider) throws -> APIReply {
        var message: [String: Any], text = "", calls: [APICall] = [], usage = APIUsage()
        switch provider {
        case .gemini:
            guard let candidate = (object["candidates"] as? [[String: Any]])?.first, let content = candidate["content"] as? [String: Any] else { throw AppError.message("Gemini returned no answer (the request may have been blocked).") }
            let reason = candidate["finishReason"] as? String ?? "STOP"
            guard reason == "STOP" else { throw AppError.message("Gemini stopped with \(reason). Try a smaller request.") }
            message = content; message["role"] = "model"
            for part in content["parts"] as? [[String: Any]] ?? [] {
                if part["thought"] as? Bool != true { text += part["text"] as? String ?? "" }
                if let call = part["functionCall"] as? [String: Any], let name = call["name"] as? String {
                    calls.append(APICall(id: call["id"] as? String ?? UUID().uuidString, name: name, arguments: call["args"] as? [String: Any] ?? [:], raw: call))
                }
            }
            let counts = object["usageMetadata"] as? [String: Any] ?? [:]
            usage.input = counts["promptTokenCount"] as? Int ?? 0
            usage.cached = counts["cachedContentTokenCount"] as? Int ?? 0
            usage.output = (counts["candidatesTokenCount"] as? Int ?? 0) + (counts["thoughtsTokenCount"] as? Int ?? 0)
        case .anthropic:
            guard let content = object["content"] as? [[String: Any]] else { throw AppError.message("Anthropic returned no content.") }
            let reason = object["stop_reason"] as? String ?? ""
            guard reason == "end_turn" || reason == "tool_use" || reason == "stop_sequence" else { throw AppError.message("Anthropic stopped with \(reason). Try a smaller request.") }
            message = ["role": "assistant", "content": content]
            for part in content {
                if part["type"] as? String == "text" { text += part["text"] as? String ?? "" }
                if part["type"] as? String == "tool_use", let id = part["id"] as? String, let name = part["name"] as? String { calls.append(APICall(id: id, name: name, arguments: part["input"] as? [String: Any] ?? [:], raw: part)) }
            }
            let counts = object["usage"] as? [String: Any] ?? [:]
            usage.cached = counts["cache_read_input_tokens"] as? Int ?? 0
            usage.cacheWrite = counts["cache_creation_input_tokens"] as? Int ?? 0
            usage.input = (counts["input_tokens"] as? Int ?? 0) + usage.cached + usage.cacheWrite
            usage.output = counts["output_tokens"] as? Int ?? 0
        default:
            guard let choice = (object["choices"] as? [[String: Any]])?.first, let content = choice["message"] as? [String: Any] else { throw AppError.message("OpenAI returned no answer.") }
            let reason = choice["finish_reason"] as? String ?? ""
            guard reason == "stop" || reason == "tool_calls" else { throw AppError.message("OpenAI stopped with \(reason). Try a smaller request.") }
            message = ["role": "assistant", "content": content["content"] ?? NSNull()]
            if let calls = content["tool_calls"] { message["tool_calls"] = calls }
            if let refusal = content["refusal"] as? String { message["refusal"] = refusal }
            text = content["content"] as? String ?? content["refusal"] as? String ?? ""
            for raw in content["tool_calls"] as? [[String: Any]] ?? [] {
                guard let id = raw["id"] as? String, let function = raw["function"] as? [String: Any], let name = function["name"] as? String,
                      let json = function["arguments"] as? String, let data = json.data(using: .utf8), let arguments = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw AppError.message("OpenAI returned invalid tool arguments.") }
                calls.append(APICall(id: id, name: name, arguments: arguments, raw: raw))
            }
            let counts = object["usage"] as? [String: Any] ?? [:], details = counts["prompt_tokens_details"] as? [String: Any] ?? [:]
            usage.input = counts["prompt_tokens"] as? Int ?? 0
            usage.cached = details["cached_tokens"] as? Int ?? 0
            usage.cacheWrite = details["cache_write_tokens"] as? Int ?? 0
            usage.output = counts["completion_tokens"] as? Int ?? 0
        }
        guard !text.isEmpty || !calls.isEmpty else { throw AppError.message("The model returned an empty answer.") }
        return APIReply(message: message, text: text, calls: calls, tokens: usage.input, usage: usage)
    }
    static func results(_ results: [[String: Any]], provider: Provider) throws -> [[String: Any]] {
        var parts: [[String: Any]] = [], extraImages: [[String: Any]] = []
        for result in results {
            let items = result["items"] as? [[String: Any]] ?? []
            let text = items.compactMap { $0["text"] as? String }.joined(separator: "\n")
            let id = result["id"] as? String ?? "", name = result["name"] as? String ?? ""
            switch provider {
            case .gemini:
                var response: [String: Any] = ["name": name, "response": ["result": text]]
                if let nativeID = result["nativeID"] as? String { response["id"] = nativeID }
                parts.append(["functionResponse": response])
            case .anthropic:
                let content = try user(items, provider: provider)["content"] ?? [["type": "text", "text": text.isEmpty ? "Done" : text]]
                parts.append(["type": "tool_result", "tool_use_id": id, "content": content, "is_error": result["failed"] as? Bool ?? false])
            default: parts.append(["role": "tool", "tool_call_id": id, "content": text.isEmpty ? "Image follows." : text])
            }
            if provider != .anthropic { extraImages += items.filter { $0["imageUrl"] != nil } }
        }
        if provider == .gemini {
            if !extraImages.isEmpty { parts += try user(extraImages, provider: provider)["parts"] as? [[String: Any]] ?? [] }
            return [["role": "user", "parts": parts]]
        }
        if provider == .anthropic { return [["role": "user", "content": parts]] }
        if !extraImages.isEmpty { parts.append(try user(extraImages, provider: provider)) }
        return parts
    }
}

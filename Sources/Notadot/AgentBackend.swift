import Foundation
import Security

protocol AgentBackend: AnyObject {
    var event: ((String, [String: Any]) -> Void)? { get set }
    var request: ((Any, String, [String: Any]) -> Void)? { get set }
    var disconnected: ((String) -> Void)? { get set }
    var running: Bool { get }
    func call(_ method: String, _ params: [String: Any], completion: @escaping (Result<[String: Any], Error>) -> Void)
    func reply(_ id: Any, _ result: [String: Any])
    func reject(_ id: Any, _ message: String)
    func stop()
}
extension Codex: AgentBackend {}

enum Provider: String, Codable, CaseIterable {
    case gemini, openai, anthropic, codex
    var title: String { switch self { case .gemini: return "Google Gemini"; case .openai: return "OpenAI"; case .anthropic: return "Anthropic"; case .codex: return "Codex CLI (existing sessions)" } }
    var baseURL: String { switch self { case .gemini: return "https://generativelanguage.googleapis.com/v1beta/"; case .openai: return "https://api.openai.com/v1/"; case .anthropic: return "https://api.anthropic.com/v1/"; case .codex: return "" } }
}

enum ProviderKeys {
    private static func query(_ provider: Provider) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "Notadot API", kSecAttrAccount as String: provider.rawValue]
    }
    static func read(_ provider: Provider) throws -> String {
        var q = query(provider); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &value)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess, let data = value as? Data, let key = String(data: data, encoding: .utf8) else { throw AppError.message("Could not read the API key from Keychain (\(status)).") }
        return key
    }
    static func save(_ key: String, provider: Provider) throws {
        let q = query(provider)
        if key.isEmpty {
            let status = SecItemDelete(q as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw AppError.message("Could not remove the API key (\(status)).") }; return
        }
        let data = Data(key.utf8)
        var status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = q; add[kSecValueData as String] = data; add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw AppError.message("Could not save the API key in Keychain (\(status)).") }
    }
}

/// Keeps the view's event vocabulary independent of the selected transport.
final class AgentClient: AgentBackend {
    var event: ((String, [String: Any]) -> Void)?
    var request: ((Any, String, [String: Any]) -> Void)?
    var disconnected: ((String) -> Void)?
    private var backend: AgentBackend?
    var running: Bool { backend?.running == true }
    func start(store: Store, ready: @escaping (Result<[String: Any], Error>) -> Void) throws {
        stop()
        let next: AgentBackend
        if store.settings.provider == .codex { next = Codex() }
        else { next = try APIAgent(provider: store.settings.provider, key: ProviderKeys.read(store.settings.provider), directory: store.directory) }
        backend = next
        next.event = { [weak self] in self?.event?($0, $1) }
        next.request = { [weak self] in self?.request?($0, $1, $2) }
        next.disconnected = { [weak self] in self?.disconnected?($0) }
        if let cli = next as? Codex {
            guard let path = Store.codexPath(store.settings.codex) else { throw AppError.message("Codex was not found. Choose an API provider in Settings or install Codex.") }
            try cli.start(path: path, cwd: FileManager.default.homeDirectoryForCurrentUser.path, title: store.settings.title, ready: ready)
        } else { ready(.success([:])) }
    }
    func call(_ method: String, _ params: [String: Any], completion: @escaping (Result<[String: Any], Error>) -> Void) {
        guard let backend = backend else { completion(.failure(AppError.message("Choose a provider and API key in Settings."))); return }
        backend.call(method, params, completion: completion)
    }
    func reply(_ id: Any, _ result: [String: Any]) { backend?.reply(id, result) }
    func reject(_ id: Any, _ message: String) { backend?.reject(id, message) }
    func stop() { backend?.stop(); backend = nil }
}

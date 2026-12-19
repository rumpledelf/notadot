import AppKit

struct Job: Codable {
    enum State: String, Codable { case working, waiting, done, failed }
    var id = UUID().uuidString
    var title: String
    var folder: String
    var model: String
    var task: String
    var started = Date()
    var threadID: String?
    var state: State = .working
    var archived = false
    var messages: [Message] = []
    var turnID: String?
    var latestReply: String { messages.last(where: { $0.role == "assistant" })?.text ?? "No reply yet." }
}

final class Jobs {
    let store: Store, codex: AgentClient
    var changed: (() -> Void)?
    var report: ((Job, String) -> Void)?
    var persistenceError: ((Error) -> Void)?
    private var loaded = Set<String>()
    private var loading = Set<String>()
    private var liveThreads: [String: String] = [:]
    init(store: Store, codex: AgentClient) { self.store = store; self.codex = codex }
    var hasWorking: Bool { store.jobs.contains { $0.state == .working || $0.turnID != nil } }
    func job(_ id: String) -> Job? { store.jobs.first { $0.id == id || $0.threadID == id || liveThreads[$0.id] == id } }
    private func index(_ id: String) -> Int? { store.jobs.firstIndex { $0.id == id } }
    func save() { do { try store.saveJobs() } catch { persistenceError?(error) }; changed?() }
    static func folder(_ raw: String, projects: [Project]) throws -> String {
        guard raw.hasPrefix("/") else { throw AppError.message("A job folder must be an absolute project path.") }
        let url = URL(fileURLWithPath: raw).standardizedFileURL.resolvingSymlinksInPath()
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory), directory.boolValue else { throw AppError.message("The job folder does not exist.") }
        guard projects.contains(where: {
            let root = URL(fileURLWithPath: $0.path).standardizedFileURL.resolvingSymlinksInPath().path
            return url.path == root || url.path.hasPrefix(root + "/")
        }) else { throw AppError.message("Choose one of your configured project folders, or a folder inside it.") }
        return url.path
    }
    func event(_ method: String, _ params: [String: Any]) -> Bool {
        guard let thread = params["threadId"] as? String, let i = store.jobs.firstIndex(where: { $0.threadID == thread || liveThreads[$0.id] == thread }) else { return false }
        switch method {
        case "turn/started": store.jobs[i].threadID = thread; store.jobs[i].state = .working; store.jobs[i].turnID = (params["turn"] as? [String: Any])?["id"] as? String
        case "item/agentMessage/delta":
            Transcript.delta(params, turn: params["turnId"] as? String ?? store.jobs[i].turnID, messages: &store.jobs[i].messages)
            changed?(); return true // Checkpoint deltas on the app timer, not for every token.
        case "item/started", "item/completed":
            if let item = params["item"] as? [String: Any] {
                if item["type"] as? String == "agentMessage" { Transcript.item(item, turn: params["turnId"] as? String ?? store.jobs[i].turnID, messages: &store.jobs[i].messages) }
                else { Transcript.tool(item, completed: method == "item/completed", messages: &store.jobs[i].messages) }
            }
        case "turn/completed":
            let turn = params["turn"] as? [String: Any] ?? [:]
            let status = turn["status"] as? String ?? "failed"
            store.jobs[i].turnID = nil; store.jobs[i].state = status == "completed" ? .done : status == "interrupted" ? .waiting : .failed
            if let error = turn["error"] as? [String: Any] { store.jobs[i].messages.append(Message(role: "error", text: error["message"] as? String ?? "Job failed.")) }
            report?(store.jobs[i], status == "completed" ? "finished" : status == "interrupted" ? "is waiting for you" : "failed")
        default: return true
        }
        save(); return true
    }
    func waiting(_ id: String) {
        guard let i = index(id), store.jobs[i].state != .waiting else { return }
        store.jobs[i].state = .waiting; save(); report?(store.jobs[i], "is waiting for you")
    }
    func approvalResolved(_ id: String) { if let i = index(id), store.jobs[i].turnID != nil { store.jobs[i].state = .working; save() } }
    func archive(_ id: String) throws {
        guard let i = index(id), store.jobs[i].turnID == nil, store.jobs[i].state != .working else { throw AppError.message("Stop the job before archiving it.") }
        store.jobs[i].archived = true; try store.saveJobs(); changed?()
    }
    func disconnected() {
        loaded.removeAll(); loading.removeAll(); liveThreads.removeAll()
        for i in store.jobs.indices where store.jobs[i].state == .working || store.jobs[i].turnID != nil { store.jobs[i].state = .waiting; store.jobs[i].turnID = nil }
        save()
    }
    private func fail(_ id: String, _ error: Error) {
        guard let i = index(id) else { return }; store.jobs[i].state = .failed; store.jobs[i].turnID = nil
        store.jobs[i].messages.append(Message(role: "error", text: error.localizedDescription)); save()
    }
}

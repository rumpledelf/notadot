import Foundation

/// A separately owned process group; output is drained continuously and bounded in memory.
final class LocalCommand {
    private let process = Process()
    private let pipe = Pipe()
    private var timer: DispatchWorkItem?
    private var group: pid_t = 0
    init(command: String, cwd: String, completion: @escaping (String, Int32) -> Void) throws {
        // Create the group before exec, avoiding a race with short-lived shell commands.
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = ["-MPOSIX", "-e", "getpgrp(0) == $$ || POSIX::setsid() >= 0 or die $!; exec '/bin/bash', '-lc', $ARGV[0];", command]
        process.currentDirectoryURL = URL(fileURLWithPath: cwd)
        process.standardInput = FileHandle.nullDevice; process.standardOutput = pipe; process.standardError = pipe
        var env = ProcessInfo.processInfo.environment
        for key in Array(env.keys) where key.contains("API_KEY") || key.contains("TOKEN") || key.contains("SECRET") { env.removeValue(forKey: key) }
        process.environment = env
        process.terminationHandler = { process in kill(-process.processIdentifier, SIGKILL) }
        try process.run(); group = process.processIdentifier
        pipe.fileHandleForWriting.closeFile()
        let timeout = DispatchWorkItem { [weak self] in self?.stop() }; timer = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 120, execute: timeout)
        DispatchQueue.global(qos: .utility).async { [self] in
            var output = Data(), truncated = false
            while true {
                let data = pipe.fileHandleForReading.readData(ofLength: 8192)
                if data.isEmpty { break }
                let remaining = max(0, 100_000 - output.count)
                output.append(data.prefix(remaining)); truncated = truncated || data.count > remaining
            }
            process.waitUntilExit()
            let text = String(decoding: output, as: UTF8.self) + (truncated ? "\n[Output truncated]" : "")
            DispatchQueue.main.async {
                self.timer?.cancel()
                completion(text, self.process.terminationStatus)
            }
        }
    }
    func stop() { if process.isRunning { if group > 0 { kill(-group, SIGKILL) }; process.terminate() } }
}

import Foundation

enum CodexAppServerError: Error, LocalizedError {
    case unavailable, protocolFailure, turnFailed, timeout

    var errorDescription: String? {
        switch self {
        case .unavailable: return "未找到本机 Codex CLI。请先安装并登录 Codex。"
        case .protocolFailure: return "Codex app-server 未返回有效结果。"
        case .turnFailed: return "Codex 本次处理失败。"
        case .timeout: return "Codex 处理超时。"
        }
    }
}

protocol CodexRequesting {
    func request(instructions: String, input: String, imageURL: URL?, schema: [String: Any]) async throws -> String
}

/// One short-lived, isolated app-server thread per request. ChatGPT login stays in Codex CLI.
final class CodexAppServerClient: CodexRequesting {
    private let codexHome: URL?

    init(codexHome: URL? = nil) { self.codexHome = codexHome }

    static func executableURL() -> URL? {
        let paths = ["/opt/homebrew/bin/codex", "/usr/local/bin/codex"] +
            (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map { "\($0)/codex" }
        return paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }).map(URL.init(fileURLWithPath:))
    }

    static func processEnvironment(codexHome: URL?, inherited: [String: String]) -> [String: String] {
        var environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin",
                           "TMPDIR": NSTemporaryDirectory(), "LANG": inherited["LANG"] ?? "en_US.UTF-8"]
        if let home = codexHome?.path ?? inherited["CODEX_HOME"] { environment["CODEX_HOME"] = home }
        return environment
    }

    func request(instructions: String, input: String, imageURL: URL? = nil,
                 schema: [String: Any]) async throws -> String {
        guard let executable = Self.executableURL() else { throw CodexAppServerError.unavailable }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["app-server", "--stdio", "-c", "mcp_servers={}"]
        process.environment = Self.processEnvironment(codexHome: codexHome,
            inherited: ProcessInfo.processInfo.environment) // Never pass an OpenAI API key or other app secrets.
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        // An empty working directory keeps repository instructions and files out of this task.
        let cwd = FileManager.default.temporaryDirectory.appendingPathComponent("AISecretary-Codex-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        process.currentDirectoryURL = cwd
        defer { try? FileManager.default.removeItem(at: cwd) }
        try process.run()
        defer {
            if process.isRunning { process.terminate() }
            try? stdin.fileHandleForWriting.close()
            try? stdout.fileHandleForReading.close()
        }
        let watchdog = Task.detached {
            try? await Task.sleep(nanoseconds: 90_000_000_000)
            if !Task.isCancelled && process.isRunning { process.terminate() }
        }
        defer { watchdog.cancel() }
        return try await withTaskCancellationHandler {
            var lines = stdout.fileHandleForReading.bytes.lines.makeAsyncIterator()
            func send(_ object: [String: Any]) throws {
                var data = try JSONSerialization.data(withJSONObject: object)
                data.append(0x0A)
                try stdin.fileHandleForWriting.write(contentsOf: data)
            }
            func next() async throws -> [String: Any] {
                while let line = try await lines.next() {
                    try Task.checkCancellation()
                    guard line.utf8.count <= 1_000_000,
                          let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
                        throw CodexAppServerError.protocolFailure
                    }
                    // A server-side request must not be auto-approved.
                    if object["id"] != nil && object["method"] != nil { throw CodexAppServerError.protocolFailure }
                    return object
                }
                throw CodexAppServerError.protocolFailure
            }
            func response(_ id: Int) async throws -> [String: Any] {
                while true {
                    let object = try await next()
                    guard let number = object["id"] as? Int, number == id else { continue }
                    guard object["error"] == nil,
                          let result = object["result"] as? [String: Any] else { throw CodexAppServerError.protocolFailure }
                    return result
                }
            }
            try send(["id": 1, "method": "initialize", "params": [
                "clientInfo": ["name": "ai-secretary", "version": "1.0"]]])
            _ = try await response(1)
            try send(["method": "initialized", "params": [:]])
            try send(["id": 2, "method": "thread/start", "params": [
                "cwd": cwd.path, "ephemeral": true, "approvalPolicy": "never",
                "sandbox": "read-only", "developerInstructions": instructions]])
            let threadResult = try await response(2)
            guard let thread = threadResult["thread"] as? [String: Any],
                  let threadID = thread["id"] as? String else { throw CodexAppServerError.protocolFailure }
            var inputs: [[String: Any]] = [["type": "text", "text": input]]
            if let imageURL { inputs.append(["type": "localImage", "path": imageURL.path]) }
            try send(["id": 3, "method": "turn/start", "params": [
                "threadId": threadID, "input": inputs, "outputSchema": schema,
                "approvalPolicy": "never", "sandboxPolicy": ["type": "readOnly", "networkAccess": false]]])
            _ = try await response(3)
            var answer: String?
            while true {
                let event = try await next()
                guard let method = event["method"] as? String,
                      let params = event["params"] as? [String: Any],
                      params["threadId"] as? String == threadID else { continue }
                if method == "item/started" || method == "item/completed" {
                    if let item = params["item"] as? [String: Any],
                       let type = item["type"] as? String,
                       !["userMessage", "agentMessage", "reasoning"].contains(type) {
                        throw CodexAppServerError.protocolFailure
                    }
                }
                if method == "item/completed", let item = params["item"] as? [String: Any],
                   item["type"] as? String == "agentMessage", let text = item["text"] as? String {
                    guard text.utf8.count <= 64_000 else { throw CodexAppServerError.protocolFailure }
                    answer = text
                }
                if method == "turn/completed" {
                    guard let turn = params["turn"] as? [String: Any], turn["status"] as? String == "completed",
                          let items = turn["items"] as? [[String: Any]],
                          items.allSatisfy({ ["userMessage", "agentMessage", "reasoning"].contains($0["type"] as? String ?? "") }),
                          let answer else { throw CodexAppServerError.turnFailed }
                    return answer
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}

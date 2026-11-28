import Foundation
import Darwin
import CopilotRuntime

enum BenchmarkRunError: Error { case usage, fifo, runtime, timeout, interrupted }
private var receivedSignal: Int32 = 0

// A process group allows timeout/interruption to stop the shell and its local model child.
private func spawnClassifier(script: String, fifo: String, output: Int32, readEnd: Int32) throws -> pid_t {
    var actions: posix_spawn_file_actions_t?
    var attributes: posix_spawnattr_t?
    guard posix_spawn_file_actions_init(&actions) == 0 else { throw BenchmarkRunError.runtime }
    defer { posix_spawn_file_actions_destroy(&actions) }
    guard posix_spawnattr_init(&attributes) == 0 else { throw BenchmarkRunError.runtime }
    defer { posix_spawnattr_destroy(&attributes) }
    guard posix_spawn_file_actions_adddup2(&actions, output, STDOUT_FILENO) == 0,
          posix_spawn_file_actions_addclose(&actions, readEnd) == 0,
          posix_spawn_file_actions_addclose(&actions, output) == 0,
          posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0,
          posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0,
          posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP)) == 0,
          posix_spawnattr_setpgroup(&attributes, 0) == 0 else { throw BenchmarkRunError.runtime }
    var arguments = ["/bin/bash", script, "--image", fifo].map { strdup($0) } + [nil]
    defer { arguments.forEach { free($0) } }
    var environment = ProcessInfo.processInfo.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer { environment.forEach { free($0) } }
    var pid: pid_t = 0
    let result = posix_spawn(&pid, "/bin/bash", &actions, &attributes, &arguments, &environment)
    guard result == 0 else { throw BenchmarkRunError.runtime }
    return pid
}

private func classify(_ data: Data, script: String, timeout: TimeInterval) throws -> String {
    var template = Array(FileManager.default.temporaryDirectory.appendingPathComponent("media-benchmark.XXXXXX").path.utf8CString)
    guard let directory = mkdtemp(&template) else { throw BenchmarkRunError.fifo }
    let directoryPath = String(cString: directory)
    defer { try? FileManager.default.removeItem(atPath: directoryPath) }
    let fifo = directoryPath + "/crop.png"
    guard chmod(directoryPath, 0o700) == 0, mkfifo(fifo, 0o600) == 0,
          chmod(fifo, 0o600) == 0 else { throw BenchmarkRunError.fifo }

    var descriptors: [Int32] = [0, 0]
    guard pipe(&descriptors) == 0 else { throw BenchmarkRunError.runtime }
    let output = descriptors[0]
    var outputWriter = descriptors[1]
    defer { close(output); if outputWriter >= 0 { close(outputWriter) } }
    guard fcntl(output, F_SETFL, O_NONBLOCK) == 0 else { throw BenchmarkRunError.runtime }
    let pid = try spawnClassifier(script: script, fifo: fifo, output: outputWriter, readEnd: output)
    close(outputWriter)
    outputWriter = -1
    var reaped = false
    var status: Int32 = 0
    defer {
        // Also stop descendants if a failed shell left any behind. No private file exists to recover.
        kill(-pid, SIGTERM)
        if !reaped {
            for _ in 0..<20 {
                if waitpid(pid, &status, WNOHANG) == pid { reaped = true; break }
                usleep(10_000)
            }
        }
        kill(-pid, SIGKILL)
        if !reaped { _ = waitpid(pid, &status, 0) }
    }
    var writer: Int32 = -1
    defer { if writer >= 0 { close(writer) } }
    var offset = 0
    var response = Data()
    var oversized = false
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
        if receivedSignal != 0 { throw BenchmarkRunError.interrupted }
        if ProcessInfo.processInfo.systemUptime >= deadline { throw BenchmarkRunError.timeout }
        // Drain without logging explanations or allowing an unbounded child response.
        while true {
            let count = read(output, &buffer, buffer.count)
            if count <= 0 { break }
            if response.count + count <= 16_384 { response.append(contentsOf: buffer.prefix(count)) }
            else { oversized = true }
        }
        let waited = waitpid(pid, &status, WNOHANG)
        if waited == pid {
            reaped = true
            guard status == 0, offset == data.count else { throw BenchmarkRunError.runtime }
            // The child may have written its final bytes between drain and waitpid.
            while true {
                let count = read(output, &buffer, buffer.count)
                if count <= 0 { break }
                if response.count + count <= 16_384 { response.append(contentsOf: buffer.prefix(count)) }
                else { oversized = true }
            }
            break
        }
        guard waited >= 0 || errno == EINTR else { throw BenchmarkRunError.runtime }
        if writer < 0 && offset < data.count {
            writer = open(fifo, O_WRONLY | O_NONBLOCK | O_CLOEXEC)
            if writer >= 0 {
                guard fcntl(writer, F_SETNOSIGPIPE, 1) == 0 else { throw BenchmarkRunError.fifo }
            } else if errno != ENXIO && errno != EINTR { throw BenchmarkRunError.fifo }
        }
        if writer >= 0 && offset < data.count {
            let written = data.withUnsafeBytes { bytes in
                write(writer, bytes.baseAddress!.advanced(by: offset), data.count - offset)
            }
            if written > 0 { offset += written }
            else if written < 0 && errno != EAGAIN && errno != EINTR { throw BenchmarkRunError.runtime }
            if offset == data.count { close(writer); writer = -1 }
        }
        usleep(10_000)
    }
    guard !oversized,
          let result = try? JSONSerialization.jsonObject(with: response) as? [String: String],
          Set(result.keys) == Set(["kind", "explanation", "source"]),
          result["source"] == "offlineVLM", let kind = result["kind"], MediaBenchmarkItem.labels.contains(kind),
          let explanation = result["explanation"], !explanation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          explanation.count <= 200 else { return "unknown" }
    return kind
}

signal(SIGINT) { receivedSignal = $0 }
signal(SIGTERM) { receivedSignal = $0 }
signal(SIGHUP) { receivedSignal = $0 }

do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    var evaluation = BenchmarkEvaluation(labels: MediaBenchmarkItem.labels)
    switch arguments.first {
    case "evaluate" where arguments.count == 2:
        try evaluation.readJSONL(String(contentsOfFile: arguments[1], encoding: .utf8))
        print(evaluation.markdown(), terminator: "")
    case "run" where arguments.count == 1:
        let script = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Tools/MediaBenchmark/classify.sh").path
        try MediaBenchmarkSource().forEachConfirmedSample { item, png in
            let prediction = try classify(png, script: script, timeout: 180)
            try evaluation.add(id: item.id, truth: item.truth, prediction: prediction)
            return (prediction, "SmolVLM2-500M-Q3_K_M@79dfd03c/llama-b10976")
        }
        print(evaluation.markdown(), terminator: "")
    case "fifo-smoke" where (3...4).contains(arguments.count):
        guard let timeout = TimeInterval(arguments[2]), timeout.isFinite, timeout > 0, timeout <= 300 else {
            throw BenchmarkRunError.usage
        }
        let synthetic = arguments.count == 4 ? try Data(contentsOf: URL(fileURLWithPath: arguments[3]))
            : Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aD1sAAAAASUVORK5CYII=")!
        guard !synthetic.isEmpty else { throw BenchmarkRunError.usage }
        print("prediction: \(try classify(synthetic, script: arguments[1], timeout: timeout))")
    default: throw BenchmarkRunError.usage
    }
} catch {
    let message: String
    switch error {
    case BenchmarkRunError.usage:
        message = "Usage: MediaBenchmark evaluate <JSONL> | run | fifo-smoke <classifier> <seconds> [synthetic-PNG]"
    case BenchmarkRunError.runtime:
        message = "Benchmark stopped: classifier/runtime or FIFO decoding failed; no metrics published."
    case BenchmarkRunError.timeout: message = "Benchmark stopped: classifier timeout; no metrics published."
    case BenchmarkRunError.interrupted: message = "Benchmark stopped: interrupted; no metrics published."
    default: message = "Benchmark stopped: invalid input, unavailable archive, or pipe failure; no metrics published."
    }
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

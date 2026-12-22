import CareCore
import Foundation

struct ToolResult: Sendable {
    /// Nil when the tool did not start, was stopped, or ended on a signal.
    var status: Int32?
    var output = Data(), error = Data()
    var text: String? { status == 0 ? String(decoding: output, as: UTF8.self) : nil }
    var errorText: String { String(decoding: error, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
}

enum Tools {
    /// Runs a tool to its end. Past the timeout or `limit` bytes of output, or when the task is cancelled, it is stopped.
    static func run(_ tool: String, _ arguments: [String], timeout: Duration, limit: Int = 32 << 20) async -> ToolResult {
        let job = ToolJob(tool, arguments, timeout, limit)
        return await withTaskCancellationHandler { await withCheckedContinuation { job.start($0) } } onCancel: { job.cancel() }
    }
    static let runner = ToolRunner { tool, arguments, timeout in await run(tool, arguments, timeout: timeout).text }
}

/// One run. Everything in it is touched only on `queue`.
private final class ToolJob: @unchecked Sendable {
    private let queue = DispatchQueue(label: "org.novrin.memoryguard.tool")
    private let process = Process(), pipes = [Pipe(), Pipe()]
    private let timeout: Duration, limit: Int
    private var data = [Data(), Data()], readers: [DispatchIO] = []
    private var open = 2, hasExited = false, isStopped = false
    private var answer: CheckedContinuation<ToolResult, Never>?

    init(_ tool: String, _ arguments: [String], _ timeout: Duration, _ limit: Int) {
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        // An app opened from Finder has no language set, and ps then writes "Café.app" as "CafM-CM-).app", which no name matches.
        process.environment = ProcessInfo.processInfo.environment.merging(["LC_ALL": "en_US.UTF-8"]) { $1 }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipes[0]; process.standardError = pipes[1]
        self.timeout = timeout; self.limit = limit
    }
    func cancel() { queue.async { self.stop() } }

    func start(_ answer: CheckedContinuation<ToolResult, Never>) {
        queue.async { [self] in
            if isStopped { return answer.resume(returning: ToolResult()) }
            self.answer = answer
            process.terminationHandler = { _ in self.queue.async { self.hasExited = true; self.finish() } }
            do { try process.run() } catch {
                process.terminationHandler = nil; self.answer = nil
                return answer.resume(returning: ToolResult(error: Data(error.localizedDescription.utf8)))
            }
            for n in 0..<2 {
                let file = dup(pipes[n].fileHandleForReading.fileDescriptor)
                let reader = DispatchIO(type: .stream, fileDescriptor: file, queue: queue) { _ in close(file) }
                readers.append(reader)
                reader.read(offset: 0, length: .max, queue: queue) { [self] done, chunk, _ in
                    if let chunk { data[n].append(contentsOf: chunk) }
                    if data[n].count > limit { stop() }
                    if done { open -= 1; finish() }
                }
            }
            let parts = timeout.components
            queue.asyncAfter(deadline: .now() + Double(parts.seconds) + Double(parts.attoseconds) * 1e-18) { [weak self] in self?.stop() }
        }
    }
    private func stop() {
        guard !isStopped else { return }
        isStopped = true
        guard answer != nil else { return }
        if process.isRunning { process.terminate() }
        queue.asyncAfter(deadline: .now() + 1) { [self] in
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            readers.forEach { $0.close(flags: .stop) } // something it started may still hold the pipe
        }
    }
    private func finish() {
        guard hasExited, open == 0, let answer else { return }
        self.answer = nil; process.terminationHandler = nil
        readers.forEach { $0.close() }; readers = []
        let ended = !isStopped && process.terminationReason == .exit
        answer.resume(returning: ToolResult(status: ended ? process.terminationStatus : nil, output: data[0], error: data[1]))
    }
}

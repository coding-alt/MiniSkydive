import Foundation

// MARK: - Controlled async Bash tool (native Swift port of actions/bash_tool.py)

/// Lets the slow planner/verifier inspect archived session memory (`history.txt`, `events.jsonl`,
/// `frames/`), check local files/processes/clipboard, or run quick shell helpers directly while
/// blocking catastrophic destructive commands and bounding execution time & output size.
public enum BashTool {

    // MARK: Safety patterns

    private struct DangerPattern {
        let regex: NSRegularExpression
        let reason: String
    }

    private static let dangerousPatterns: [DangerPattern] = [
        DangerPattern(
            regex: try! NSRegularExpression(
                pattern: "\\brm\\s+-[^\\s]*r[^\\s]*\\s+(?:/\\s*$|/\\*|~/?\\s*$|~/?\\*|\\$HOME\\b)",
                options: [.caseInsensitive]
            ),
            reason: "destructive recursive delete on root/home"
        ),
        DangerPattern(
            regex: try! NSRegularExpression(
                pattern: "\\b(?:mkfs|diskutil\\s+erase|dd\\s+if=.*of=/dev/)",
                options: [.caseInsensitive]
            ),
            reason: "disk formatting / raw device overwrite"
        ),
        DangerPattern(
            regex: try! NSRegularExpression(
                pattern: "\\b(?:shutdown|reboot|halt|poweroff)\\b",
                options: [.caseInsensitive]
            ),
            reason: "system power command"
        ),
        DangerPattern(
            regex: try! NSRegularExpression(pattern: ":\\(\\)\\s*\\{\\s*:\\s*\\|\\s*:\\s*&\\s*\\}\\s*;\\s*:"),
            reason: "fork bomb"
        ),
    ]

    private static let directiveRegex = try! NSRegularExpression(
        pattern: "^(?:run_bash|bash)\\s+(.+)$",
        options: [.caseInsensitive, .dotMatchesLineSeparators]
    )

    // MARK: - Directive parsing

    /// Parse `run_bash <cmd>` or `bash <cmd>` from the slow model's `next_action_plan`.
    ///
    /// Preserves multi-line shell scripts and heredocs (e.g. `cat <<'EOF' > app.py\n...\nEOF`).
    public static func parseBashDirective(_ plan: String) -> String? {
        let text = plan.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return nil }
        let full = NSRange(location: 0, length: (text as NSString).length)
        guard let m = directiveRegex.firstMatch(in: text, options: [], range: full),
              m.range.location == 0,
              m.numberOfRanges >= 2 else {
            return nil
        }
        let ns = text as NSString
        var cmd = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)

        // Unwrap matching outer quotes only if the entire single-line command was wrapped in quotes
        if !cmd.contains("\n"), cmd.count >= 2, let first = cmd.first, let last = cmd.last,
           (first == "\"" && last == "\"") || (first == "'" && last == "'") {
            let inner = String(cmd.dropFirst().dropLast())
            if !inner.contains(first) {
                cmd = inner
            }
        }
        let trimmed = cmd.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Safety check

    public static func checkSafety(_ command: String) -> String? {
        let full = NSRange(location: 0, length: (command as NSString).length)
        for pattern in dangerousPatterns {
            if pattern.regex.firstMatch(in: command, options: [], range: full) != nil {
                return pattern.reason
            }
        }
        return nil
    }

    // MARK: - Execution

    /// Execute a shell command asynchronously with safety checks, timeout, and bounded output.
    public static func runSafeBash(
        command: String,
        cwd: String,
        timeoutS: Double = 30.0,
        maxOutputChars: Int = 6000
    ) async -> BashExecResult {
        let t0 = Date().timeIntervalSince1970
        if let reason = checkSafety(command) {
            return BashExecResult(
                command: command,
                exitCode: -1,
                stdout: "",
                stderr: reason,
                elapsedMs: (Date().timeIntervalSince1970 - t0) * 1000.0,
                blocked: true,
                blockReason: reason
            )
        }

        let runner = BashProcessRunner(
            command: command,
            cwd: cwd,
            timeoutS: max(1.0, timeoutS),
            maxOutputChars: max(1, maxOutputChars),
            startedAt: t0
        )
        return await withCheckedContinuation { (continuation: CheckedContinuation<BashExecResult, Never>) in
            runner.start(continuation: continuation)
        }
    }
}

// MARK: - Process runner

/// Runs `/bin/zsh -c <command>` with pipe readers, a hard timeout (SIGTERM then SIGKILL) and
/// single-resume continuation bookkeeping.
private final class BashProcessRunner: @unchecked Sendable {

    private let lock = NSLock()
    private var didFinish = false

    private let command: String
    private let cwd: String
    private let timeoutS: Double
    private let maxOutputChars: Int
    private let startedAt: Double

    private var outData = Data()
    private var errData = Data()
    private var timeoutWork: DispatchWorkItem?
    private var process: Process?

    init(command: String, cwd: String, timeoutS: Double, maxOutputChars: Int, startedAt: Double) {
        self.command = command
        self.cwd = cwd
        self.timeoutS = timeoutS
        self.maxOutputChars = maxOutputChars
        self.startedAt = startedAt
    }

    private func elapsedMs() -> Double {
        (Date().timeIntervalSince1970 - startedAt) * 1000.0
    }

    /// Bounded chunked read so a chatty command can never balloon memory.
    private static func readBounded(_ handle: FileHandle, cap: Int) -> Data {
        var data = Data()
        while true {
            let chunk: Data?
            do {
                chunk = try handle.read(upToCount: 65536)
            } catch {
                break
            }
            guard let chunk, !chunk.isEmpty else { break }
            if data.count < cap {
                let remaining = cap - data.count
                data.append(chunk.prefix(remaining))
            }
        }
        return data
    }

    private func appendOutput(_ data: Data, isStderr: Bool) {
        lock.lock()
        if isStderr {
            errData.append(data)
        } else {
            outData.append(data)
        }
        lock.unlock()
    }

    private func decode(_ data: Data) -> String {
        let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        let limit = maxOutputChars * 2
        if text.count > limit {
            return String(text.prefix(limit))
        }
        return text
    }

    /// Resume the continuation exactly once; returns false if another path already finished.
    private func finish(_ result: BashExecResult, continuation: CheckedContinuation<BashExecResult, Never>) -> Bool {
        lock.lock()
        if didFinish {
            lock.unlock()
            return false
        }
        didFinish = true
        let work = timeoutWork
        timeoutWork = nil
        lock.unlock()
        work?.cancel()
        continuation.resume(returning: result)
        return true
    }

    func start(continuation: CheckedContinuation<BashExecResult, Never>) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
        proc.arguments = ["-c", command]
        proc.currentDirectoryURL = URL(fileURLWithPath: cwd)

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        proc.standardInput = FileHandle.nullDevice

        self.process = proc

        let byteCap = maxOutputChars * 2 * 4 // room for multi-byte UTF-8 before char truncation
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let data = BashProcessRunner.readBounded(outPipe.fileHandleForReading, cap: byteCap)
            self?.appendOutput(data, isStderr: false)
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let data = BashProcessRunner.readBounded(errPipe.fileHandleForReading, cap: byteCap)
            self?.appendOutput(data, isStderr: true)
            group.leave()
        }

        proc.terminationHandler = { [weak self] finished in
            let status = Int(finished.terminationStatus)
            group.notify(queue: .global(qos: .userInitiated)) {
                guard let self else { return }
                self.lock.lock()
                let out = self.outData
                let err = self.errData
                let elapsed = self.elapsedMs()
                self.lock.unlock()
                _ = self.finish(
                    BashExecResult(
                        command: self.command,
                        exitCode: status,
                        stdout: self.decode(out),
                        stderr: self.decode(err),
                        elapsedMs: elapsed
                    ),
                    continuation: continuation
                )
            }
        }

        do {
            try proc.run()
        } catch {
            _ = finish(
                BashExecResult(
                    command: command,
                    exitCode: -1,
                    stdout: "",
                    stderr: "failed to launch /bin/zsh: \(error.localizedDescription)",
                    elapsedMs: elapsedMs()
                ),
                continuation: continuation
            )
            return
        }

        // Hard timeout: SIGTERM, then SIGKILL shortly after, and resolve immediately.
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let alreadyDone = self.didFinish
            self.lock.unlock()
            if alreadyDone { return }

            if let p = self.process, p.isRunning {
                p.terminate() // SIGTERM
            }
            let pid = self.process?.processIdentifier ?? -1
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.5) {
                if pid > 0 {
                    kill(pid, SIGKILL)
                }
            }
            _ = self.finish(
                BashExecResult(
                    command: self.command,
                    exitCode: -1,
                    stdout: "",
                    stderr: String(format: "Command timed out after %.1fs", self.timeoutS),
                    elapsedMs: self.elapsedMs(),
                    timedOut: true
                ),
                continuation: continuation
            )
        }
        lock.lock()
        timeoutWork = work
        lock.unlock()
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeoutS, execute: work)
    }
}

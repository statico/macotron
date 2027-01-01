// CLIProvider.swift — Claude Code or Codex as a model, through the tool the user
// already installed and signed in to
import Foundation
import os

public final class CLIProvider: AIProvider, @unchecked Sendable {
    public enum Tool: String, Sendable {
        case claude, codex

        var title: String { self == .claude ? "Claude Code" : "Codex" }
    }

    /// Nobody waits this long on purpose; it stops a stuck child from living forever.
    private static let deadline = Duration.seconds(600)

    public let providerName = "cli"
    private let tool: Tool
    private let model: String?
    private let web: Bool

    /// `web` lets the tool search the web and read pages while it answers.
    public init(tool: Tool, model: String? = nil, web: Bool = false) {
        self.tool = tool
        self.model = model
        self.web = web
    }

    public func chat(messages: [AIChatMessage], options: AIRequestOptions) async throws -> String {
        try await stream(messages: messages, options: options, onChunk: { _ in })
    }

    public func stream(
        messages: [AIChatMessage],
        options: AIRequestOptions,
        onChunk: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        let tool = tool
        let normalized = try AIChatMessages.normalize(messages)
        let located = await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: Self.locate(tool)) }
        }
        guard let path = located else {
            throw AIProviderError.failed("\(tool.title) is not installed. Macotron looked for the `\(tool.rawValue)` command.")
        }
        // An empty folder, so neither tool picks up a project's files or rules.
        let cwd = FileManager.default.temporaryDirectory.appending(path: "macotron-ai", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = Self.arguments(tool, model: options.model ?? model, system: options.systemPrompt, web: web)
        process.currentDirectoryURL = cwd
        // A GUI app gets a bare PATH, and an npm-installed tool starts with
        // `#!/usr/bin/env node`, which normally sits beside it.
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = [
            URL(fileURLWithPath: path).deletingLastPathComponent().path(percentEncoded: false),
            "/opt/homebrew/bin", "/usr/local/bin", environment["PATH"] ?? "/usr/bin:/bin",
        ].joined(separator: ":")
        process.environment = environment

        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        // Without this, a tool that exits before reading its prompt kills Macotron with SIGPIPE.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        let (output, feed) = AsyncStream.makeStream(of: Data.self)
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                feed.finish()
            } else {
                feed.yield(data)
            }
        }
        let complaints = OSAllocatedUnfairLock(initialState: Data())
        stderr.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            complaints.withLock { $0.append(data) }
        }

        do {
            try process.run()
        } catch {
            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            throw AIProviderError.failed("\(tool.title) did not start: \(error.localizedDescription)")
        }
        let prompt = Self.prompt(tool, normalized, system: options.systemPrompt)
        // Off this thread: a long chat can outgrow the pipe before the tool reads it.
        DispatchQueue.global(qos: .userInitiated).async {
            try? stdin.fileHandleForWriting.write(contentsOf: Data(prompt.utf8))
            try? stdin.fileHandleForWriting.close()
        }
        let watchdog = Task {
            try await Task.sleep(for: Self.deadline)
            Self.stop(process)
        }
        defer {
            watchdog.cancel()
            Self.stop(process)
            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
        }

        var full = ""
        var newParagraph = false
        var buffer = Data()
        // Cancelling the task ends the loop, and the defer above ends the tool.
        for await data in output {
            buffer.append(data)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<newline])
                buffer = Data(buffer[buffer.index(after: newline)...])
                switch Self.event(tool, line) {
                case .message:
                    newParagraph = !full.isEmpty
                case .text(let text):
                    let chunk = newParagraph ? "\n\n" + text : text
                    newParagraph = false
                    full += chunk
                    onChunk(chunk)
                case .done(let reply):
                    // Nothing streamed, but the closing event carries the reply.
                    if full.isEmpty, let reply, !reply.isEmpty {
                        full = reply
                        onChunk(reply)
                    }
                    return full
                case .failed(let message):
                    throw AIProviderError.failed(Self.explain(tool, message))
                case nil:
                    break
                }
            }
        }
        try Task.checkCancellation()
        // Ended with no closing event: the reason, if any, is on stderr, which
        // can land a moment after stdout closes.
        try await Task.sleep(for: .milliseconds(100))
        let reason = complaints.withLock { String(decoding: $0.suffix(2000), as: UTF8.self) }
            .trimmingCharacters(in: .whitespacesAndNewlines)
        throw AIProviderError.failed(
            reason.isEmpty ? "\(tool.title) stopped before it finished." : Self.explain(tool, reason)
        )
    }

    /// Ask first, then insist.
    private static func stop(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    // MARK: - Talking to the tools

    /// Text in, text out: no tools but the web ones, no project or user rules,
    /// nothing saved to the tool's own history.
    static func arguments(_ tool: Tool, model: String?, system: String?, web: Bool) -> [String] {
        let modelArgs = model.map { ["--model", $0] } ?? []
        switch tool {
        case .claude:
            return ["-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
                    "--no-session-persistence", "--safe-mode", "--strict-mcp-config",
                    "--tools", web ? "WebSearch,WebFetch" : "",
                    // Without the Read tool, `@/some/path` in a message still pulls that file in.
                    "--settings", #"{"permissions":{"deny":["Read"]}}"#]
                // Nobody is there to approve a call, so these two are approved up front.
                + (web ? ["--allowedTools", "WebSearch,WebFetch"] : [])
                + (system.map { ["--system-prompt", $0] } ?? []) + modelArgs
        case .codex:
            return ["exec", "--json", "--skip-git-repo-check", "--ephemeral", "--ignore-rules",
                    "--sandbox", "read-only",
                    // Cached pages, not live ones: Codex can read the user's files, and a
                    // live page could trick it into putting them in an address it opens.
                    "-c", web ? #"web_search="cached""# : #"web_search="disabled""#] + modelArgs + ["-"]
        }
    }

    /// Both tools take one prompt, so earlier turns go in as a transcript.
    static func prompt(_ tool: Tool, _ messages: [AIChatMessage], system: String?) -> String {
        var parts: [String] = []
        // Codex has no flag for a system prompt.
        if tool == .codex, let system { parts.append(system) }
        if messages.count > 1 {
            parts.append("The conversation so far:")
            parts += messages.dropLast().map { "<\($0.role)>\n\($0.content)\n</\($0.role)>" }
            parts.append("Reply to this next message:")
        }
        parts.append(messages.last?.content ?? "")
        return parts.joined(separator: "\n\n")
    }

    enum Event: Equatable {
        /// The tool starts to write again, such as after a web search.
        case message
        case text(String)
        case done(String?)
        case failed(String)
    }

    /// One line of a tool's JSON output, or nil when it carries nothing we show.
    static func event(_ tool: Tool, _ line: Data) -> Event? {
        guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = json["type"] as? String else { return nil }
        switch (tool, type) {
        case (.claude, "stream_event"):
            let event = json["event"] as? [String: Any]
            if event?["type"] as? String == "message_start" { return .message }
            let delta = event?["delta"] as? [String: Any]
            if delta?["stop_reason"] as? String == "refusal" {
                return .failed(AIProviderError.refused.localizedDescription)
            }
            return (delta?["text"] as? String).map { .text($0) }
        case (.claude, "result"):
            let result = json["result"] as? String
            if json["is_error"] as? Bool == true {
                let errors = (json["errors"] as? [String])?.joined(separator: "\n")
                return .failed(result ?? errors ?? "Claude Code reported an error.")
            }
            return .done(result)
        case (.codex, "item.completed"):
            // Codex sends whole messages, not tokens.
            guard let item = json["item"] as? [String: Any], item["type"] as? String == "agent_message",
                  let text = item["text"] as? String else { return nil }
            return .text(text + "\n\n")
        case (.codex, "turn.completed"):
            return .done(nil)
        case (.codex, "turn.failed"):
            return .failed(AIErrorBody.message(in: json) ?? "Codex reported an error.")
        default:
            // Codex also emits a bare "error" while it retries; turn.failed is the final word.
            return nil
        }
    }

    private static func explain(_ tool: Tool, _ message: String) -> String {
        let lower = message.lowercased()
        if lower.contains("/login") || lower.contains("not logged in") || lower.contains("codex login") {
            return "\(tool.title) is not signed in. Run `\(tool.rawValue)` in Terminal and sign in, then try again."
        }
        if lower.contains("unknown option") || lower.contains("unexpected argument") {
            return "This version of \(tool.title) is too old. Update it, then try again."
        }
        return message
    }

    // MARK: - Finding the tool

    /// The usual install folders first, then whatever the user's shell finds,
    /// which is slower but covers nvm and the like.
    private static func locate(_ tool: Tool) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        let folders = [".local/bin", ".claude/local", ".bun/bin", ".npm-global/bin", ".volta/bin"]
            .map { (home as NSString).appendingPathComponent($0) } + ["/opt/homebrew/bin", "/usr/local/bin"]
        let candidates = folders.map { "\($0)/\(tool.rawValue)" }
        if let found = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) { return found }

        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
        shell.arguments = ["-lic", "command -v \(tool.rawValue)"]
        // A file, not a pipe: a job that a startup file leaves running holds a
        // pipe open, and reading it to the end would wait for that job.
        let found = FileManager.default.temporaryDirectory.appending(path: "macotron-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: found.path(percentEncoded: false), contents: nil),
              let output = try? FileHandle(forWritingTo: found) else { return nil }
        defer {
            try? output.close()
            try? FileManager.default.removeItem(at: found)
        }
        shell.standardInput = FileHandle.nullDevice
        shell.standardOutput = output
        shell.standardError = FileHandle.nullDevice
        guard (try? shell.run()) != nil else { return nil }
        // A startup file that waits for something must not hold the chat up.
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
            if shell.isRunning { kill(shell.processIdentifier, SIGKILL) }
        }
        shell.waitUntilExit()
        let text = String(decoding: (try? Data(contentsOf: found)) ?? Data(), as: UTF8.self)
        // Startup files print things too, so take the last line that is a program.
        return text.split(separator: "\n").map(String.init).last {
            $0.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0)
        }
    }
}

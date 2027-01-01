// AIProvider.swift — Protocol and factory for AI provider backends
import Foundation

/// Options passed to AI providers for chat/stream requests
public struct AIRequestOptions: Sendable {
    public let model: String?
    /// Nil leaves the limit to the provider, or to a default where one is required.
    public let maxTokens: Int?
    /// Nil leaves sampling to the provider. Newer Claude models reject it.
    public let temperature: Double?
    public let systemPrompt: String?

    public init(
        model: String? = nil,
        maxTokens: Int? = nil,
        temperature: Double? = nil,
        systemPrompt: String? = nil
    ) {
        self.model = model
        self.maxTokens = maxTokens
        self.temperature = temperature
        self.systemPrompt = systemPrompt
    }
}

public struct AIChatMessage: Sendable, Equatable {
    public let role: String
    public let content: String

    public init(role: String, content: String) {
        self.role = role
        self.content = content
    }

    public static func user(_ content: String) -> AIChatMessage {
        AIChatMessage(role: "user", content: content)
    }
}

public enum AIChatMessageError: Error, Equatable, LocalizedError {
    case invalidRole(String)
    case emptyContent
    case emptyMessages

    public var errorDescription: String? {
        switch self {
        case .invalidRole(let role): return "Invalid message role: \(role)"
        case .emptyContent: return "Message content must not be empty"
        case .emptyMessages: return "messages must not be empty"
        }
    }
}

public enum AIChatMessages {
    public static func normalize(_ messages: [AIChatMessage]) throws -> [AIChatMessage] {
        guard !messages.isEmpty else { throw AIChatMessageError.emptyMessages }
        var out: [AIChatMessage] = []
        out.reserveCapacity(messages.count)
        for message in messages {
            let role = message.role.lowercased()
            guard role == "user" || role == "assistant" else {
                throw AIChatMessageError.invalidRole(message.role)
            }
            guard !message.content.isEmpty else {
                throw AIChatMessageError.emptyContent
            }
            out.append(AIChatMessage(role: role, content: message.content))
        }
        return out
    }
}

/// `base` + `path` as a URL, or a reason a person can act on. Base URLs and
/// model names are typed into Settings, so neither may be force-unwrapped.
func endpoint(_ base: String, _ path: String) throws -> URL {
    let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines.union(["/"]))
    guard let url = URL(string: trimmed + path), let host = url.host(), !host.isEmpty,
          url.scheme == "https" || url.scheme == "http" else {
        throw AIProviderError.invalidURL(base)
    }
    return url
}

/// One SSE round trip for the HTTP providers: send `request`, fail the same way
/// on a non-200, then feed every `data:` payload to `delta` and accumulate what
/// it returns. `delta` returns nil for an event that carries no text, and throws
/// for one that ends the reply early.
func streamSSE(
    _ request: URLRequest,
    onChunk: @escaping @Sendable (String) -> Void,
    delta: ([String: Any]) throws -> String?
) async throws -> String {
    var full = ""
    do {
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw AIProviderError.invalidResponse }
        guard http.statusCode == 200 else {
            var body = Data()
            for try await byte in bytes { body.append(byte) }
            throw AIProviderError.httpError(
                statusCode: http.statusCode, message: AIErrorBody.message(from: body)
            )
        }
        // False once the stream says it is done.
        func read(_ line: Data) throws -> Bool {
            guard line.starts(with: Data("data:".utf8)) else { return true }
            let payload = line.dropFirst(5)
            if String(decoding: payload, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "[DONE]" { return false }
            guard let event = try? JSONSerialization.jsonObject(with: Data(payload)) as? [String: Any]
            else { return true }
            // A stream that already answered 200 reports trouble in-band.
            if let error = event["error"], !(error is NSNull) {
                throw AIProviderError.failed(AIErrorBody.message(in: event) ?? "The model stopped with an error.")
            }
            guard let text = try delta(event), !text.isEmpty else { return true }
            full += text
            onChunk(text)
            return true
        }
        // Not `bytes.lines`: that also splits on U+2028 and U+0085, which JSON
        // may hold unescaped, and both halves of such an event would be lost.
        var line = Data()
        var open = true
        for try await byte in bytes {
            guard byte == 0x0A else {
                line.append(byte)
                continue
            }
            open = try read(line)
            line.removeAll(keepingCapacity: true)
            if !open { break }
        }
        if open { _ = try read(line) }
    } catch let error as URLError {
        throw AIProviderError.networkError(underlying: error)
    }
    if full.isEmpty { throw AIProviderError.invalidResponse }
    return full
}

/// The sentence inside a provider's error JSON. They do not agree on a shape:
/// OpenAI, Anthropic and Gemini nest `error.message`, xAI sends `error` as a
/// string, Mistral sends `detail`, and Cerebras a bare `message`.
enum AIErrorBody {
    static func message(from data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) {
            // Gemini wraps the object in an array on its streaming endpoint.
            let object = json as? [String: Any] ?? (json as? [[String: Any]])?.first
            if let object, let message = message(in: object) { return message }
        }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return "The server gave no reason." }
        if text.hasPrefix("<") { return "The server sent a web page instead of an API reply. Check the base URL." }
        return String(text.prefix(300))
    }

    static func message(in object: [String: Any]) -> String? {
        let nested = object["error"] as? [String: Any]
        let candidates = [nested?["message"], object["error"], object["detail"], object["message"]]
        return candidates.lazy.compactMap { $0 as? String }.first { !$0.isEmpty }
    }
}

/// Protocol all AI providers must conform to
public protocol AIProvider: AnyObject, Sendable {
    /// The provider name (e.g. "claude", "openai", "gemini", "local")
    var providerName: String { get }

    /// Send a chat message and receive the full response
    func chat(messages: [AIChatMessage], options: AIRequestOptions) async throws -> String

    /// Stream a chat response, calling onChunk for each piece, returning the full result
    func stream(
        messages: [AIChatMessage],
        options: AIRequestOptions,
        onChunk: @escaping @Sendable (String) -> Void
    ) async throws -> String
}

/// Errors that AI providers can throw. Plugins show these to people as they are.
public enum AIProviderError: Error, LocalizedError {
    case missingAPIKey
    case invalidURL(String)
    case invalidResponse
    case httpError(statusCode: Int, message: String)
    case notAvailable(reason: String)
    case networkError(underlying: Error)
    /// The model declined, or a filter stopped the reply.
    case refused
    /// Anything that already reads as a sentence.
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "No API key is set. Add one in Settings → Plugins."
        case .invalidURL(let url):
            return url.isEmpty ? "No base URL is set. Add one in Settings → Plugins."
                : "\u{201C}\(url)\u{201D} is not a valid http or https address."
        case .invalidResponse:
            return "Received an invalid response from the API."
        case .httpError(401, let message):
            return "The API key was not accepted: \(message)"
        case .httpError(let code, let message):
            return "HTTP \(code): \(message)"
        case .notAvailable(let reason):
            return "Provider not available: \(reason)"
        case .networkError(let error):
            return "Network error: \(error.localizedDescription)"
        case .refused:
            return "The model declined to answer this."
        case .failed(let message):
            return message
        }
    }
}

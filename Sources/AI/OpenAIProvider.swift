// OpenAIProvider.swift — OpenAI Chat Completions, and every server that copies it
import Foundation

public final class OpenAIProvider: AIProvider, @unchecked Sendable {
    public let providerName = "openai"

    private static let openAI = "https://api.openai.com/v1"

    private let apiKey: String?
    private let defaultModel: String?
    private let baseURL: String
    /// True for anything but api.openai.com. Those servers may need no key
    /// (Ollama, LM Studio) and can be asked which model they have.
    private let isCompatible: Bool

    /// `baseURL` includes the version path, such as `https://api.groq.com/openai/v1`.
    public init(
        apiKey: String? = nil,
        model: String? = nil,
        baseURL: String? = nil
    ) {
        self.apiKey = apiKey
        self.baseURL = baseURL ?? Self.openAI
        self.isCompatible = !self.baseURL.hasPrefix("https://api.openai.com")
        self.defaultModel = model ?? (isCompatible ? nil : "gpt-6.2-sol")
    }

    public func chat(messages: [AIChatMessage], options: AIRequestOptions) async throws -> String {
        try await stream(messages: messages, options: options, onChunk: { _ in })
    }

    public func stream(
        messages: [AIChatMessage],
        options: AIRequestOptions,
        onChunk: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        var request = try self.request("/chat/completions")
        let normalized = try AIChatMessages.normalize(messages)
        var apiMessages: [[String: Any]] = []
        if let systemPrompt = options.systemPrompt {
            apiMessages.append(["role": "system", "content": systemPrompt])
        }
        apiMessages.append(contentsOf: normalized.map {
            ["role": $0.role, "content": $0.content]
        })

        var body: [String: Any] = ["stream": true, "messages": apiMessages]
        if let model = options.model ?? defaultModel {
            body["model"] = model
        } else {
            body["model"] = try await firstModel()
        }
        if let maxTokens = options.maxTokens {
            // OpenAI's reasoning models reject the old name; most copies only know it.
            body[isCompatible ? "max_tokens" : "max_completion_tokens"] = maxTokens
        }
        if let temperature = options.temperature {
            body["temperature"] = temperature
        }
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        return try await streamSSE(request, onChunk: onChunk) { event in
            guard let choice = (event["choices"] as? [[String: Any]])?.first else { return nil }
            if choice["finish_reason"] as? String == "content_filter" { throw AIProviderError.refused }
            return (choice["delta"] as? [String: Any])?["content"] as? String
        }
    }

    private func request(_ path: String) throws -> URLRequest {
        if !isCompatible, apiKey?.isEmpty != false { throw AIProviderError.missingAPIKey }
        var request = URLRequest(url: try endpoint(baseURL, path))
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.timeoutInterval = 300
        return request
    }

    /// The first chat model the server lists, for when nobody named one.
    private func firstModel() async throws -> String {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await URLSession.shared.data(for: request("/models"))
        } catch let error as URLError {
            throw AIProviderError.networkError(underlying: error)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw AIProviderError.httpError(statusCode: status, message: AIErrorBody.message(from: data))
        }
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let ids = (json?["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        guard let id = ids.first(where: { !$0.contains("embed") }) else {
            throw AIProviderError.failed("The server lists no models. Install one, or enter a model name in Settings → Plugins.")
        }
        return id
    }
}

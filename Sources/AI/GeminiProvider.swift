import Foundation

public final class GeminiProvider: AIProvider, @unchecked Sendable {
    public let providerName = "gemini"

    private let apiKey: String?
    private let defaultModel: String
    private let baseURL: String

    public init(apiKey: String? = nil, model: String? = nil, baseURL: String? = nil) {
        self.apiKey = apiKey
        self.defaultModel = model ?? "gemini-3.8-flash"
        self.baseURL = baseURL ?? "https://generativelanguage.googleapis.com"
    }

    public func chat(messages: [AIChatMessage], options: AIRequestOptions) async throws -> String {
        try await stream(messages: messages, options: options, onChunk: { _ in })
    }

    public func stream(
        messages: [AIChatMessage],
        options: AIRequestOptions,
        onChunk: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        guard let key = apiKey, !key.isEmpty else { throw AIProviderError.missingAPIKey }
        let model = options.model ?? defaultModel
        let name = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? model
        var request = URLRequest(
            url: try endpoint(baseURL, "/v1beta/models/\(name):streamGenerateContent?alt=sse")
        )
        request.httpMethod = "POST"
        request.httpBody = try GeminiAPI.body(messages: messages, options: options)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.timeoutInterval = 300

        return try await streamSSE(request, onChunk: onChunk) { event in
            if (event["promptFeedback"] as? [String: Any])?["blockReason"] != nil { throw AIProviderError.refused }
            return GeminiAPI.text(from: event)
        }
    }
}

enum GeminiAPI {
    static func body(messages: [AIChatMessage], options: AIRequestOptions) throws -> Data {
        let normalized = try AIChatMessages.normalize(messages)
        var payload: [String: Any] = [
            "contents": normalized.map { msg -> [String: Any] in
                [
                    "role": msg.role == "assistant" ? "model" : "user",
                    "parts": [["text": msg.content]],
                ]
            },
        ]
        var config: [String: Any] = [:]
        if let maxTokens = options.maxTokens { config["maxOutputTokens"] = maxTokens }
        if let temperature = options.temperature { config["temperature"] = temperature }
        if !config.isEmpty { payload["generationConfig"] = config }
        if let system = options.systemPrompt, !system.isEmpty {
            payload["systemInstruction"] = ["parts": [["text": system]]]
        }
        return try JSONSerialization.data(withJSONObject: payload)
    }

    static func text(from json: [String: Any]) -> String? {
        guard let candidates = json["candidates"] as? [[String: Any]],
              let content = candidates.first?["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else { return nil }
        let texts = parts.compactMap { $0["text"] as? String }
        return texts.isEmpty ? nil : texts.joined()
    }
}

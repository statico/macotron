import Foundation
import Testing
@testable import AI

@Suite("GeminiAPI")
struct GeminiAPITests {
    @Test("reads candidate text")
    func parse() {
        let event: [String: Any] = [
            "candidates": [["content": ["parts": [["text": "Hello"], ["text": " world"]]]]],
        ]
        #expect(GeminiAPI.text(from: event) == "Hello world")
    }
}


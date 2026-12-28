import Foundation

/// Client for Arena's *official* API (https://platform.arena.ai/docs/api):
/// OpenAI-compatible `GET /v1/models` and streaming
/// `POST /v1/chat/completions` at `https://api.arena.ai/v1`, authenticated
/// with a personal API key (`Authorization: Bearer …`). The default model
/// `arena-auto` lets Arena route each request itself.
///
/// This is the network core of the native chat UI: no WKWebView, no session
/// cookies, no screen-scraping. Requests are billed to the key owner's
/// Arena workspace balance (see ios/README.md, "Native chat").
enum ArenaAPIError: Error {
    case http(status: Int, body: String)
    case malformedResponse
}

enum ArenaAPIClient {
    private static var baseURL: URL { URL(string: "https://api.arena.ai/v1")! }

    /// `GET /v1/models` — ids of models the key may call, `arena-auto` first.
    static func fetchModelIDs(apiKey: String) async throws -> [String] {
        var request = URLRequest(url: baseURL.appendingPathComponent("models"))
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ArenaAPIError.malformedResponse
        }
        guard http.statusCode == 200 else {
            throw ArenaAPIError.http(
                status: http.statusCode,
                body: String(data: data, encoding: .utf8) ?? ""
            )
        }
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let entries = object?["data"] as? [[String: Any]] ?? []
        var ids = entries.compactMap { $0["id"] as? String }
        if !ids.contains("arena-auto") {
            ids.insert("arena-auto", at: 0)
        }
        return ids
    }

    /// `POST /v1/chat/completions` with `stream: true`; calls `onDelta` on
    /// the caller's executor for every streamed text chunk (SSE `data:` lines
    /// in OpenAI chunk format). Throws `ArenaAPIError.http` on non-200, with
    /// the response body included so auth/balance problems are diagnosable.
    static func streamChat(
        apiKey: String,
        model: String,
        messages: [(role: String, content: String)],
        onDelta: @escaping (String) -> Void
    ) async throws {
        var request = URLRequest(url: baseURL.appendingPathComponent("chat/completions"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 600
        let payload: [String: Any] = [
            "model": model,
            "stream": true,
            "messages": messages.map { ["role": $0.role, "content": $0.content] },
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ArenaAPIError.malformedResponse
        }
        guard http.statusCode == 200 else {
            var body = ""
            for try await line in bytes.lines {
                body += line + "\n"
            }
            throw ArenaAPIError.http(status: http.statusCode, body: body)
        }

        for try await line in bytes.lines {
            guard line.hasPrefix("data:") else { continue }
            let payloadText = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if payloadText == "[DONE]" { break }
            guard let data = payloadText.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = object["choices"] as? [[String: Any]],
                  let delta = choices.first?["delta"] as? [String: Any],
                  let content = delta["content"] as? String else {
                continue
            }
            onDelta(content)
        }
    }
}

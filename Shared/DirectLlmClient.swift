import Foundation

struct DirectLlmResult {
    let success: Bool
    let content: String
    let error: String
}

/// Lightweight OpenAI-compatible Chat Completions client using native URLSession.
final class DirectLlmClient {
    static func resolveChatCompletionsUrl(_ baseUrl: String) -> String {
        let trimmed = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trimmed.hasSuffix("/chat/completions") {
            return trimmed
        }
        return "\(trimmed)/chat/completions"
    }

    func complete(
        config: CopilotConfig,
        messages: [[String: Any]],
        temperature: Double = 0.5,
        maxTokens: Int = 1024
    ) async -> DirectLlmResult {
        guard config.hasValidDirectApi else {
            return DirectLlmResult(
                success: false,
                content: "",
                error: "未启用或未完整填写手机直连 API（Base URL / Model / API Key）"
            )
        }

        let endpoint = DirectLlmClient.resolveChatCompletionsUrl(config.directApiBaseUrl)
        let first = await post(
            endpoint: endpoint,
            apiKey: config.directApiKey.trimmingCharacters(in: .whitespacesAndNewlines),
            model: config.directApiModel.trimmingCharacters(in: .whitespacesAndNewlines),
            messages: messages,
            temperature: temperature,
            maxTokens: maxTokens,
            includeJsonFormat: true
        )

        if !first.success && first.error.hasPrefix("HTTP 400") {
            return await post(
                endpoint: endpoint,
                apiKey: config.directApiKey.trimmingCharacters(in: .whitespacesAndNewlines),
                model: config.directApiModel.trimmingCharacters(in: .whitespacesAndNewlines),
                messages: messages,
                temperature: temperature,
                maxTokens: maxTokens,
                includeJsonFormat: false
            )
        }
        return first
    }

    private func post(
        endpoint: String,
        apiKey: String,
        model: String,
        messages: [[String: Any]],
        temperature: Double,
        maxTokens: Int,
        includeJsonFormat: Bool
    ) async -> DirectLlmResult {
        guard let url = URL(string: endpoint) else {
            return DirectLlmResult(success: false, content: "", error: "无效的 API 地址：\(endpoint)")
        }

        var payload: [String: Any] = [
            "model": model,
            "messages": messages,
            "temperature": temperature,
            "max_tokens": maxTokens,
        ]
        if includeJsonFormat {
            payload["response_format"] = ["type": "json_object"]
        }

        guard let bodyData = try? JSONSerialization.data(withJSONObject: payload, options: []) else {
            return DirectLlmResult(success: false, content: "", error: "请求 JSON 序列化失败")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 55
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = bodyData

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
            let rawText = String(data: data, encoding: .utf8) ?? ""

            guard (200...299).contains(statusCode) else {
                return DirectLlmResult(
                    success: false,
                    content: "",
                    error: "HTTP \(statusCode): \(String(rawText.prefix(220)))"
                )
            }

            guard let root = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any],
                  let choices = root["choices"] as? [[String: Any]],
                  let firstChoice = choices.first,
                  let message = firstChoice["message"] as? [String: Any] else {
                return DirectLlmResult(success: false, content: "", error: "模型响应格式异常")
            }

            let content = extractMessageContent(message["content"])
            if content.isEmpty {
                return DirectLlmResult(success: false, content: "", error: "模型返回内容为空")
            }
            return DirectLlmResult(success: true, content: content, error: "")
        } catch {
            return DirectLlmResult(success: false, content: "", error: error.localizedDescription)
        }
    }

    private func extractMessageContent(_ value: Any?) -> String {
        if let str = value as? String {
            return str
        }
        if let parts = value as? [[String: Any]] {
            return parts.compactMap { $0["text"] as? String }.joined()
        }
        return ""
    }
}

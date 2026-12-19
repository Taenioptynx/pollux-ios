import Foundation

struct CopilotConfig: Codable, Equatable {
    var hostEnabled: Bool = true
    var hostIp: String = ""
    var hostPort: Int = 8766
    var deviceId: String = "iphone"
    var hostSupportsVision: Bool = true
    /// True = full deep reasoning on Host (higher quality); False = fast mode (`reasoning_effort="none"`).
    var deepThinkingEnabled: Bool = true

    var directApiEnabled: Bool = false
    var directApiBaseUrl: String = "https://api.openai.com/v1"
    var directApiKey: String = ""
    var directApiModel: String = "gpt-4o-mini"
    var directApiSupportsVision: Bool = true

    var copilotPersona: String = ""

    /// Current conversation target/person for Host profile reading & archiving (empty = no target / no archive).
    var currentTarget: String = ""
    /// All known targets synced from Host or manually registered.
    var recentTargets: [String] = []
    /// Curated subset of targets allowed to appear in Pollux Keyboard's quick picker.
    var keyboardTargets: [String] = []
    /// False = show all `recentTargets` in Keyboard; True = show only curated `keyboardTargets`.
    var hasCustomKeyboardTargets: Bool = false
    var autoArchiveToHost: Bool = true

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hostEnabled = try c.decodeIfPresent(Bool.self, forKey: .hostEnabled) ?? true
        hostIp = try c.decodeIfPresent(String.self, forKey: .hostIp) ?? ""
        hostPort = try c.decodeIfPresent(Int.self, forKey: .hostPort) ?? 8766
        deviceId = try c.decodeIfPresent(String.self, forKey: .deviceId) ?? "iphone"
        hostSupportsVision = try c.decodeIfPresent(Bool.self, forKey: .hostSupportsVision) ?? true
        deepThinkingEnabled = try c.decodeIfPresent(Bool.self, forKey: .deepThinkingEnabled) ?? true
        directApiEnabled = try c.decodeIfPresent(Bool.self, forKey: .directApiEnabled) ?? false
        directApiBaseUrl = try c.decodeIfPresent(String.self, forKey: .directApiBaseUrl) ?? "https://api.openai.com/v1"
        directApiKey = try c.decodeIfPresent(String.self, forKey: .directApiKey) ?? ""
        directApiModel = try c.decodeIfPresent(String.self, forKey: .directApiModel) ?? "gpt-4o-mini"
        directApiSupportsVision = try c.decodeIfPresent(Bool.self, forKey: .directApiSupportsVision) ?? true
        copilotPersona = try c.decodeIfPresent(String.self, forKey: .copilotPersona) ?? ""
        currentTarget = try c.decodeIfPresent(String.self, forKey: .currentTarget) ?? ""
        recentTargets = try c.decodeIfPresent([String].self, forKey: .recentTargets) ?? []
        keyboardTargets = try c.decodeIfPresent([String].self, forKey: .keyboardTargets) ?? []
        hasCustomKeyboardTargets = try c.decodeIfPresent(Bool.self, forKey: .hasCustomKeyboardTargets) ?? false
        autoArchiveToHost = try c.decodeIfPresent(Bool.self, forKey: .autoArchiveToHost) ?? true
    }

    var trimmedCurrentTarget: String {
        currentTarget.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Targets shown inside Pollux Keyboard's target picker bar.
    var activeKeyboardTargets: [String] {
        if hasCustomKeyboardTargets {
            return keyboardTargets.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        return recentTargets.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    func isTargetVisibleInKeyboard(_ rawName: String) -> Bool {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return false }
        return activeKeyboardTargets.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame })
    }

    mutating func setTargetVisibleInKeyboard(_ rawName: String, visible: Bool) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if !hasCustomKeyboardTargets {
            keyboardTargets = recentTargets
            hasCustomKeyboardTargets = true
        }
        if visible {
            if !keyboardTargets.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                keyboardTargets.append(name)
            }
        } else {
            keyboardTargets.removeAll(where: { $0.caseInsensitiveCompare(name) == .orderedSame })
        }
    }

    var hasValidHost: Bool {
        hostEnabled && !hostIp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (1...65535).contains(hostPort)
    }

    var hasValidDirectApi: Bool {
        directApiEnabled
            && !directApiBaseUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !directApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !directApiModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    mutating func registerTarget(_ rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        var list = recentTargets.filter { $0.caseInsensitiveCompare(name) != .orderedSame }
        list.insert(name, at: 0)
        recentTargets = Array(list.prefix(15))
    }

    mutating func mergeKnownTargets(_ names: [String]) {
        var merged = recentTargets
        for raw in names {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty { continue }
            if !merged.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                merged.append(name)
            }
        }
        recentTargets = Array(merged.prefix(20))
    }

    static let syncPrefix = "pollux-cfg://"

    func exportSyncCode() -> String {
        guard let data = try? JSONEncoder().encode(self) else { return "" }
        return CopilotConfig.syncPrefix + data.base64EncodedString()
    }

    static func importSyncCode(_ raw: String) -> CopilotConfig? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(syncPrefix) else { return nil }
        let b64 = String(trimmed.dropFirst(syncPrefix.count))
        guard let data = Data(base64Encoded: b64),
              let decoded = try? JSONDecoder().decode(CopilotConfig.self, from: data) else {
            return nil
        }
        return decoded
    }
}

struct CopilotSuggestion: Codable, Equatable, Identifiable {
    var id: String { "\(label)-\(text)" }
    let label: String
    let text: String
    let rationale: String

    init(label: String, text: String, rationale: String = "") {
        self.label = label
        self.text = text
        self.rationale = rationale
    }
}

struct CopilotAdvice: Codable, Equatable {
    let timestampMs: Int64
    let sourceDesc: String
    let backendUsed: String
    let analysis: String
    let nextStep: String
    let suggestions: [CopilotSuggestion]
    let rawPreview: String
    let targetName: String
    let contextSummary: String
    var archivedToHost: Bool

    init(
        timestampMs: Int64,
        sourceDesc: String,
        backendUsed: String,
        analysis: String,
        nextStep: String,
        suggestions: [CopilotSuggestion],
        rawPreview: String,
        targetName: String = "",
        contextSummary: String = "",
        archivedToHost: Bool = false
    ) {
        self.timestampMs = timestampMs
        self.sourceDesc = sourceDesc
        self.backendUsed = backendUsed
        self.analysis = analysis
        self.nextStep = nextStep
        self.suggestions = suggestions
        self.rawPreview = rawPreview
        self.targetName = targetName
        self.contextSummary = contextSummary
        self.archivedToHost = archivedToHost
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        timestampMs = try c.decode(Int64.self, forKey: .timestampMs)
        sourceDesc = try c.decode(String.self, forKey: .sourceDesc)
        backendUsed = try c.decode(String.self, forKey: .backendUsed)
        analysis = try c.decode(String.self, forKey: .analysis)
        nextStep = try c.decode(String.self, forKey: .nextStep)
        suggestions = try c.decode([CopilotSuggestion].self, forKey: .suggestions)
        rawPreview = try c.decodeIfPresent(String.self, forKey: .rawPreview) ?? ""
        targetName = try c.decodeIfPresent(String.self, forKey: .targetName) ?? ""
        contextSummary = try c.decodeIfPresent(String.self, forKey: .contextSummary) ?? ""
        archivedToHost = try c.decodeIfPresent(Bool.self, forKey: .archivedToHost) ?? false
    }
}

struct CopilotSharedSnapshot: Codable, Equatable {
    var loading: Bool = false
    var statusText: String = "参谋待命：轻点背面截屏，或在键盘点「帮我回」"
    var errorText: String = ""
    var advice: CopilotAdvice? = nil
    var updatedAtMs: Int64 = 0
}

enum CopilotResponseParser {
    static func parse(
        rawContent: String,
        sourceDesc: String,
        backendUsed: String,
        targetName: String = "",
        contextSummary: String = "",
        timestampMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> CopilotAdvice {
        let cleaned = stripThinkingAndFences(rawContent).trimmingCharacters(in: .whitespacesAndNewlines)

        if let jsonObj = extractJsonDictionary(cleaned) {
            let analysis = firstNonBlankString(
                jsonObj,
                keys: ["analysis", "summary", "situation", "context", "observation"]
            ) ?? "已分析当前上下文"

            let nextStep = firstNonBlankString(
                jsonObj,
                keys: ["next_step", "nextStep", "action_guide", "operation", "tip", "advice"]
            ) ?? ""

            let suggestions = parseSuggestions(jsonObj)
            return CopilotAdvice(
                timestampMs: timestampMs,
                sourceDesc: sourceDesc,
                backendUsed: backendUsed,
                analysis: analysis,
                nextStep: nextStep,
                suggestions: Array(suggestions.prefix(3)),
                rawPreview: String(cleaned.prefix(300)),
                targetName: targetName,
                contextSummary: contextSummary
            )
        }

        // Plain-text fallback when model ignores JSON formatting
        let lines = cleaned
            .components(separatedBy: .newlines)
            .map { line -> String in
                var s = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if s.hasPrefix("- ") || s.hasPrefix("* ") {
                    s = String(s.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                }
                return s
            }
            .filter { !$0.isEmpty }

        let fallbackSuggestions: [CopilotSuggestion]
        if lines.count >= 2 {
            fallbackSuggestions = lines.prefix(3).enumerated().map { idx, line in
                CopilotSuggestion(label: "建议 \(idx + 1)", text: line)
            }
        } else if !cleaned.isEmpty {
            fallbackSuggestions = [CopilotSuggestion(label: "参考回复", text: String(cleaned.prefix(240)))]
        } else {
            fallbackSuggestions = []
        }

        return CopilotAdvice(
            timestampMs: timestampMs,
            sourceDesc: sourceDesc,
            backendUsed: backendUsed,
            analysis: "模型返回了纯文本建议",
            nextStep: "",
            suggestions: fallbackSuggestions,
            rawPreview: String(cleaned.prefix(300)),
            targetName: targetName,
            contextSummary: contextSummary
        )
    }

    static func stripThinkingAndFences(_ raw: String) -> String {
        var text = raw
        if let thinkRegex = try? NSRegularExpression(pattern: "<think>[\\s\\S]*?</think>", options: [.caseInsensitive]) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = thinkRegex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let fenceRegex = try? NSRegularExpression(pattern: "```(?:json)?\\s*([\\s\\S]*?)\\s*```", options: [.caseInsensitive]) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            if let match = fenceRegex.firstMatch(in: text, options: [], range: range),
               match.numberOfRanges >= 2,
               let innerRange = Range(match.range(at: 1), in: text) {
                return String(text[innerRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return text
    }

    private static func extractJsonDictionary(_ text: String) -> [String: Any]? {
        guard let start = text.firstIndex(of: "{"),
              let end = text.lastIndex(of: "}"),
              start < end else {
            return nil
        }
        let slice = String(text[start...end])
        guard let data = slice.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
              let dict = parsed as? [String: Any] else {
            return nil
        }
        return dict
    }

    private static func parseSuggestions(_ dict: [String: Any]) -> [CopilotSuggestion] {
        let candidateKeys = ["suggestions", "replies", "options", "drafts", "candidates"]
        var rawArray: [Any]?
        for key in candidateKeys {
            if let arr = dict[key] as? [Any] {
                rawArray = arr
                break
            }
        }
        guard let array = rawArray else { return [] }

        var results: [CopilotSuggestion] = []
        for (idx, item) in array.enumerated() {
            if let str = item as? String {
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    results.append(CopilotSuggestion(label: "建议 \(idx + 1)", text: trimmed))
                }
            } else if let obj = item as? [String: Any] {
                guard let text = firstNonBlankString(obj, keys: ["text", "reply", "content", "message", "draft"]) else {
                    continue
                }
                let label = firstNonBlankString(obj, keys: ["label", "style", "tone", "title"]) ?? "建议 \(idx + 1)"
                let rationale = firstNonBlankString(obj, keys: ["rationale", "reason", "why", "note"]) ?? ""
                results.append(CopilotSuggestion(label: label, text: text, rationale: rationale))
            }
        }
        return results
    }

    private static func firstNonBlankString(_ dict: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let val = dict[key] as? String {
                let trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }
}

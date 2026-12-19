import Foundation
import Network
import UIKit

struct HostInferenceResult {
    let success: Bool
    let content: String
    let error: String
}

struct HostAsyncSubmitResult {
    let accepted: Bool
    let jobId: String
    let statusText: String
    let targetLoaded: Bool
    let shortMemoryTurns: Int
    let error: String
}

struct HostCapabilityResponse {
    let success: Bool
    let payload: [String: Any]
    let error: String
}

struct PulledCopilotState {
    let ok: Bool
    let snapshot: CopilotSharedSnapshot?
    let currentTarget: String?
    let recentTargets: [String]
    let keyboardTargets: [String]?
    let hasCustomKeyboardTargets: Bool
}

/// Short-lived native TCP JSONL v2 client speaking the Pollux Host protocol (default port 8766).
/// Supports inference (`inference:host`), target profile lookup (`memory.profile_get`),
/// target list sync (`memory.profile_list`), and post-turn archiving (`memory.consolidate`).
final class HostTcpCopilotClient {
    func submitAsyncJob(
        config: CopilotConfig,
        target: String,
        ocrText: String,
        clipboardText: String,
        draftText: String,
        userHint: String,
        sourceDesc: String,
        visionDataUrl: String?,
        includeImage: Bool,
        persona: String,
        timeoutSeconds: TimeInterval = 8
    ) async -> HostAsyncSubmitResult {
        var params: [String: Any] = [
            "target": target,
            "ocr_text": ocrText,
            "clipboard_text": clipboardText,
            "draft_text": draftText,
            "user_hint": userHint,
            "source_desc": sourceDesc,
            "include_image": includeImage,
            "persona": persona,
            "reasoning_effort": config.deepThinkingEnabled ? "" : "none",
        ]
        if includeImage, let imgUrl = visionDataUrl, !imgUrl.isEmpty {
            params["vision_data_url"] = imgUrl
        }
        let res = await callHostCapability(
            config: config,
            providerId: "copilot:host",
            operation: "copilot.submit_async",
            params: params,
            taskId: "ios-copilot-async-\(UUID().uuidString.prefix(8))",
            timeoutSeconds: timeoutSeconds
        )
        guard res.success, (res.payload["accepted"] as? Bool) == true else {
            return HostAsyncSubmitResult(
                accepted: false,
                jobId: "",
                statusText: "",
                targetLoaded: false,
                shortMemoryTurns: 0,
                error: res.error.isEmpty ? "Host 未受理异步参谋任务" : res.error
            )
        }
        return HostAsyncSubmitResult(
            accepted: true,
            jobId: (res.payload["job_id"] as? String) ?? "",
            statusText: (res.payload["statusText"] as? String) ?? "Host 后台分析中...",
            targetLoaded: (res.payload["target_loaded"] as? Bool) ?? false,
            shortMemoryTurns: (res.payload["short_memory_turns"] as? Int) ?? 0,
            error: ""
        )
    }

    func complete(
        config: CopilotConfig,
        messages: [[String: Any]],
        taskId: String,
        timeoutSeconds: TimeInterval = 115
    ) async -> HostInferenceResult {
        var params: [String: Any] = [
            "messages": messages,
            "response_format": ["type": "json_object"],
            "max_tokens": 4096,
            "temperature": 0.5,
            "timeout_seconds": Int(max(15, min(115, timeoutSeconds - 5))),
        ]
        if !config.deepThinkingEnabled {
            params["reasoning_effort"] = "none"
        }
        let res = await callHostCapability(
            config: config,
            providerId: "inference:host",
            operation: "complete",
            params: params,
            taskId: taskId,
            timeoutSeconds: timeoutSeconds
        )
        guard res.success else {
            return HostInferenceResult(success: false, content: "", error: res.error)
        }
        if let extracted = Self.extractModelContent(res.payload), !extracted.isEmpty {
            return HostInferenceResult(success: true, content: extracted, error: "")
        }
        return HostInferenceResult(success: false, content: "", error: "Host 推理返回内容为空")
    }

    func fetchTargetProfile(
        config: CopilotConfig,
        target: String,
        timeoutSeconds: TimeInterval = 6
    ) async -> [String: Any]? {
        let clean = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, config.hasValidHost else { return nil }
        let res = await callHostCapability(
            config: config,
            providerId: "memory:host",
            operation: "memory.profile_get",
            params: ["target": clean],
            taskId: "ios-copilot-prof-\(UUID().uuidString.prefix(8))",
            timeoutSeconds: timeoutSeconds
        )
        guard res.success, let prof = res.payload["target_profile"] as? [String: Any], !prof.isEmpty else {
            return nil
        }
        return prof
    }

    func listTargetProfiles(
        config: CopilotConfig,
        limit: Int = 30,
        timeoutSeconds: TimeInterval = 8
    ) async -> (Bool, [String], String) {
        guard config.hasValidHost else {
            return (false, [], "请先配置并开启 Pollux Host IP")
        }
        let res = await callHostCapability(
            config: config,
            providerId: "memory:host",
            operation: "memory.profile_list",
            params: ["limit": limit],
            taskId: "ios-copilot-list-\(UUID().uuidString.prefix(8))",
            timeoutSeconds: timeoutSeconds
        )
        guard res.success else {
            return (false, [], res.error)
        }
        let rows = res.payload["profiles"] as? [[String: Any]] ?? []
        let names = rows.compactMap { ($0["target_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return (true, names, "")
    }

    func archiveTurn(
        config: CopilotConfig,
        target: String,
        contextSnippet: String,
        selectedReply: String,
        analysis: String = "",
        timeoutSeconds: TimeInterval = 12
    ) async -> (Bool, String) {
        let cleanTarget = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTarget.isEmpty else {
            return (false, "未设置当前应对目标")
        }
        guard config.hasValidHost else {
            return (false, "Host 未配置")
        }

        var messages: [[String: Any]] = []
        let cleanCtx = contextSnippet.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanCtx.isEmpty {
            messages.append(["speaker": "target", "text": String(cleanCtx.prefix(900))])
        }
        let cleanReply = selectedReply.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanReply.isEmpty {
            messages.append(["speaker": "self", "text": String(cleanReply.prefix(600))])
        }
        guard !messages.isEmpty else {
            return (false, "没有可留档的对话内容")
        }

        var ownerCmds: [String] = []
        if !analysis.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ownerCmds.append("参谋局势摘要：\(analysis.prefix(200))")
        }

        let params: [String: Any] = [
            "target": cleanTarget,
            "target_id": cleanTarget,
            "recipient": cleanTarget,
            "messages": messages,
            "owner_commands": ownerCmds,
        ]
        let res = await callHostCapability(
            config: config,
            providerId: "memory:host",
            operation: "memory.consolidate",
            params: params,
            taskId: "ios-copilot-arch-\(UUID().uuidString.prefix(8))",
            timeoutSeconds: timeoutSeconds
        )
        if res.success {
            return (true, "已归档到 Host · \(cleanTarget)")
        }
        return (false, res.error)
    }

    func pushCopilotState(
        config: CopilotConfig,
        snapshot: CopilotSharedSnapshot?,
        currentTarget: String?,
        recentTargets: [String]?,
        keyboardTargets: [String]? = nil,
        hasCustomKeyboardTargets: Bool? = nil,
        timeoutSeconds: TimeInterval = 5
    ) async {
        guard config.hasValidHost else { return }
        var params: [String: Any] = [:]
        if let snap = snapshot,
           let data = try? JSONEncoder().encode(snap),
           let obj = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] {
            params["snapshot"] = obj
        }
        if let target = currentTarget {
            params["current_target"] = target.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let recents = recentTargets {
            params["recent_targets"] = recents
        }
        if let kbTargets = keyboardTargets {
            params["keyboard_targets"] = kbTargets
            params["has_custom_keyboard_targets"] = hasCustomKeyboardTargets ?? true
        }
        guard !params.isEmpty else { return }
        _ = await callHostCapability(
            config: config,
            providerId: "copilot:host",
            operation: "copilot.state_set",
            params: params,
            taskId: "ios-copilot-sync-\(UUID().uuidString.prefix(8))",
            timeoutSeconds: timeoutSeconds
        )
    }

    func pullCopilotState(
        config: CopilotConfig,
        timeoutSeconds: TimeInterval = 5
    ) async -> PulledCopilotState {
        guard config.hasValidHost else {
            return PulledCopilotState(
                ok: false, snapshot: nil, currentTarget: nil,
                recentTargets: [], keyboardTargets: nil, hasCustomKeyboardTargets: false
            )
        }
        let res = await callHostCapability(
            config: config,
            providerId: "copilot:host",
            operation: "copilot.state_get",
            params: [:],
            taskId: "ios-copilot-pull-\(UUID().uuidString.prefix(8))",
            timeoutSeconds: timeoutSeconds
        )
        guard res.success, let state = res.payload["state"] as? [String: Any] else {
            return PulledCopilotState(
                ok: false, snapshot: nil, currentTarget: nil,
                recentTargets: [], keyboardTargets: nil, hasCustomKeyboardTargets: false
            )
        }
        var parsedSnapshot: CopilotSharedSnapshot? = nil
        if let snapDict = state["snapshot"] as? [String: Any],
           let data = try? JSONSerialization.data(withJSONObject: snapDict, options: []),
           let decoded = try? JSONDecoder().decode(CopilotSharedSnapshot.self, from: data) {
            parsedSnapshot = decoded
        }
        let target = state["current_target"] as? String
        let recents = (state["recent_targets"] as? [String]) ?? []
        let hasCustomKb = (state["has_custom_keyboard_targets"] as? Bool) ?? false
        let kbTargets = state["keyboard_targets"] as? [String]
        return PulledCopilotState(
            ok: true,
            snapshot: parsedSnapshot,
            currentTarget: target,
            recentTargets: recents,
            keyboardTargets: kbTargets,
            hasCustomKeyboardTargets: hasCustomKb
        )
    }

    func resetSession(
        config: CopilotConfig,
        target: String,
        timeoutSeconds: TimeInterval = 5
    ) async -> (Bool, String) {
        guard config.hasValidHost else {
            return (false, "未配置 Pollux Host")
        }
        let clean = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let res = await callHostCapability(
            config: config,
            providerId: "copilot:host",
            operation: "copilot.session_reset",
            params: clean.isEmpty ? [:] : ["target": clean],
            taskId: "ios-copilot-rst-\(UUID().uuidString.prefix(8))",
            timeoutSeconds: timeoutSeconds
        )
        if res.success {
            return (true, clean.isEmpty ? "已重置全部短记忆" : "已开新话题（清空 \(clean) 短记忆）")
        }
        return (false, res.error)
    }

    func callHostCapability(
        config: CopilotConfig,
        providerId: String,
        operation: String,
        params: [String: Any],
        taskId: String,
        timeoutSeconds: TimeInterval = 30
    ) async -> HostCapabilityResponse {
        guard config.hasValidHost else {
            return HostCapabilityResponse(success: false, payload: [:], error: "未配置 Pollux Host 地址")
        }

        let host = NWEndpoint.Host(config.hostIp.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: config.hostPort)) else {
            return HostCapabilityResponse(success: false, payload: [:], error: "无效端口 \(config.hostPort)")
        }

        let requestId = UUID().uuidString
        let deviceId = config.deviceId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "iphone"
            : config.deviceId.trimmingCharacters(in: .whitespacesAndNewlines)

        let helloFrame: [String: Any] = [
            "type": "hello",
            "device": deviceId,
            "device_id": deviceId,
            "platform": "ios",
            "hostname": await MainActor.run { UIDevice.current.name },
            "ios_version": await MainActor.run { UIDevice.current.systemVersion },
            "protocol_version": 2,
            "queue_snapshot": [],
        ]

        let capabilityFrame: [String: Any] = [
            "type": "vm_host_capability",
            "request_id": requestId,
            "task_id": taskId,
            "provider_id": providerId,
            "operation": operation,
            "params": params,
        ]

        return await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "com.pollux.ios.hosttcp.\(requestId.prefix(6))")
            let conn = NWConnection(host: host, port: port, using: .tcp)

            var finished = false
            var lineBuffer = Data()

            func finish(_ result: HostCapabilityResponse) {
                guard !finished else { return }
                finished = true
                conn.cancel()
                continuation.resume(returning: result)
            }

            let timeoutItem = DispatchWorkItem {
                finish(HostCapabilityResponse(success: false, payload: [:], error: "连接或等待 Pollux Host 超时"))
            }
            queue.asyncAfter(deadline: .now() + timeoutSeconds, execute: timeoutItem)

            func sendJsonLine(_ obj: [String: Any], completion: ((Error?) -> Void)? = nil) {
                guard var data = try? JSONSerialization.data(withJSONObject: obj, options: []) else {
                    completion?(NSError(domain: "PolluxTCP", code: -1, userInfo: [NSLocalizedDescriptionKey: "JSON 编码失败"]))
                    return
                }
                data.append(0x0A)
                conn.send(content: data, completion: .contentProcessed { err in
                    completion?(err)
                })
            }

            func receiveLoop() {
                conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                    if let error = error {
                        timeoutItem.cancel()
                        finish(HostCapabilityResponse(success: false, payload: [:], error: "TCP 读取失败：\(error.localizedDescription)"))
                        return
                    }
                    if let chunk = data, !chunk.isEmpty {
                        lineBuffer.append(chunk)
                        while let nlIndex = lineBuffer.firstIndex(of: 0x0A) {
                            let lineData = lineBuffer.prefix(upTo: nlIndex)
                            lineBuffer.removeSubrange(...nlIndex)
                            if lineData.isEmpty { continue }
                            if let msg = try? JSONSerialization.jsonObject(with: lineData, options: []) as? [String: Any] {
                                let msgType = msg["type"] as? String ?? ""
                                if msgType == "vm_host_capability_result",
                                   (msg["request_id"] as? String) == requestId {
                                    timeoutItem.cancel()
                                    let res = msg["result"] as? [String: Any] ?? [:]
                                    let ok = (res["success"] as? Bool) == true
                                    if ok {
                                        finish(HostCapabilityResponse(success: true, payload: res, error: ""))
                                    } else {
                                        let err = (res["message"] as? String)
                                            ?? (res["status"] as? String)
                                            ?? "Host 能力调用失败"
                                        finish(HostCapabilityResponse(success: false, payload: res, error: err))
                                    }
                                    return
                                }
                            }
                        }
                    }
                    if isComplete {
                        timeoutItem.cancel()
                        finish(HostCapabilityResponse(success: false, payload: [:], error: "Pollux Host 连接已断开"))
                        return
                    }
                    if !finished {
                        receiveLoop()
                    }
                }
            }

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    sendJsonLine(helloFrame) { err in
                        if let err = err {
                            timeoutItem.cancel()
                            finish(HostCapabilityResponse(success: false, payload: [:], error: "发送 hello 失败：\(err.localizedDescription)"))
                            return
                        }
                        sendJsonLine(capabilityFrame) { err2 in
                            if let err2 = err2 {
                                timeoutItem.cancel()
                                finish(HostCapabilityResponse(success: false, payload: [:], error: "发送请求失败：\(err2.localizedDescription)"))
                                return
                            }
                            receiveLoop()
                        }
                    }
                case .failed(let err):
                    timeoutItem.cancel()
                    finish(HostCapabilityResponse(success: false, payload: [:], error: "无法连接 Host：\(err.localizedDescription)"))
                case .waiting(let err):
                    timeoutItem.cancel()
                    finish(HostCapabilityResponse(success: false, payload: [:], error: "Host 网络不可达：\(err.localizedDescription)"))
                default:
                    break
                }
            }

            conn.start(queue: queue)
        }
    }

    private static func extractModelContent(_ res: [String: Any]) -> String? {
        guard let resp = res["response"] as? [String: Any],
              let choices = resp["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any] else {
            return nil
        }
        return message["content"] as? String
    }
}

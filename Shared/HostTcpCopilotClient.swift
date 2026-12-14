import Foundation
import Network
import UIKit

struct HostInferenceResult {
    let success: Bool
    let content: String
    let error: String
}

/// Short-lived native TCP JSONL v2 client speaking the Pollux Host protocol (default port 8766).
/// Works cleanly inside both iOS AppIntents (Back Tap Shortcuts) and Keyboard Extensions.
final class HostTcpCopilotClient {
    func complete(
        config: CopilotConfig,
        messages: [[String: Any]],
        taskId: String,
        timeoutSeconds: TimeInterval = 50
    ) async -> HostInferenceResult {
        guard config.hasValidHost else {
            return HostInferenceResult(success: false, content: "", error: "未配置 Pollux Host 地址")
        }

        let host = NWEndpoint.Host(config.hostIp.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: config.hostPort)) else {
            return HostInferenceResult(success: false, content: "", error: "无效端口 \(config.hostPort)")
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
            "provider_id": "inference:host",
            "operation": "complete",
            "params": [
                "messages": messages,
                "response_format": ["type": "json_object"],
                "max_tokens": 1200,
                "temperature": 0.5,
                "timeout_seconds": Int(timeoutSeconds - 5),
            ] as [String: Any],
        ]

        return await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "com.pollux.ios.hosttcp")
            let conn = NWConnection(host: host, port: port, using: .tcp)

            var finished = false
            var lineBuffer = Data()

            func finish(_ result: HostInferenceResult) {
                guard !finished else { return }
                finished = true
                conn.cancel()
                continuation.resume(returning: result)
            }

            let timeoutItem = DispatchWorkItem {
                finish(HostInferenceResult(success: false, content: "", error: "连接或等待 Pollux Host 超时"))
            }
            queue.asyncAfter(deadline: .now() + timeoutSeconds, execute: timeoutItem)

            func sendJsonLine(_ obj: [String: Any], completion: ((Error?) -> Void)? = nil) {
                guard var data = try? JSONSerialization.data(withJSONObject: obj, options: []) else {
                    completion?(NSError(domain: "PolluxTCP", code: -1, userInfo: [NSLocalizedDescriptionKey: "JSON 编码失败"]))
                    return
                }
                data.append(0x0A) // '\n'
                conn.send(content: data, completion: .contentProcessed { err in
                    completion?(err)
                })
            }

            func receiveLoop() {
                conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                    if let error = error {
                        timeoutItem.cancel()
                        finish(HostInferenceResult(success: false, content: "", error: "TCP 读取失败：\(error.localizedDescription)"))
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
                                    if ok, let extracted = Self.extractModelContent(res), !extracted.isEmpty {
                                        finish(HostInferenceResult(success: true, content: extracted, error: ""))
                                    } else {
                                        let err = (res["message"] as? String)
                                            ?? (res["status"] as? String)
                                            ?? "Host 推理失败"
                                        finish(HostInferenceResult(success: false, content: "", error: err))
                                    }
                                    return
                                }
                            }
                        }
                    }
                    if isComplete {
                        timeoutItem.cancel()
                        finish(HostInferenceResult(success: false, content: "", error: "Pollux Host 连接已断开"))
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
                            finish(HostInferenceResult(success: false, content: "", error: "发送 hello 失败：\(err.localizedDescription)"))
                            return
                        }
                        sendJsonLine(capabilityFrame) { err2 in
                            if let err2 = err2 {
                                timeoutItem.cancel()
                                finish(HostInferenceResult(success: false, content: "", error: "发送推理请求失败：\(err2.localizedDescription)"))
                                return
                            }
                            receiveLoop()
                        }
                    }
                case .failed(let err):
                    timeoutItem.cancel()
                    finish(HostInferenceResult(success: false, content: "", error: "无法连接 Host：\(err.localizedDescription)"))
                case .waiting(let err):
                    timeoutItem.cancel()
                    finish(HostInferenceResult(success: false, content: "", error: "Host 网络不可达：\(err.localizedDescription)"))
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

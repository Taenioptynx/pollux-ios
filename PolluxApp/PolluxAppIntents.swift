import AppIntents
import Foundation
import UserNotifications

/// Apple Shortcuts action ("Pollux 看屏参谋").
///
/// Bind to iPhone Back Tap (轻点背面两下/三下), Action Button (操作按钮), or AssistiveTouch (小白点):
///   Step 1: Take Screenshot (系统原生「截屏」，不存入相册)
///   Step 2: Pollux 看屏参谋 (传入上一步截图，可选目标名与补充意图)
/// Runs silently in the background (`openAppWhenRun = false`) and syncs 2-3 suggestions to Pollux Keyboard.
struct AnalyzeScreenIntent: AppIntent {
    static var title: LocalizedStringResource = "Pollux 看屏参谋"
    static var description = IntentDescription("分析当前屏幕截图，结合当前目标档案生成 2-3 条回复与操作建议，并自动同步到 Pollux 参谋键盘。")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "屏幕截图")
    var screenshot: IntentFile?

    @Parameter(title: "当前应对目标（可选，不填则用当前已设目标）")
    var targetName: String?

    @Parameter(title: "补充意图（可选）")
    var userHint: String?

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let imgData = screenshot?.data
        let hint = userHint?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let explicitTarget = targetName?.trimmingCharacters(in: .whitespacesAndNewlines), !explicitTarget.isEmpty {
            var cfg = PolluxSharedStore.shared.loadConfig()
            cfg.currentTarget = explicitTarget
            cfg.registerTarget(explicitTarget)
            PolluxSharedStore.shared.saveConfig(cfg)
        }

        let cfg = PolluxSharedStore.shared.loadConfig()
        if cfg.hasValidHost {
            let (submitted, submitMsg) = await CopilotAdvisorEngine.shared.submitAsyncAdvice(
                imageData: imgData,
                clipboardText: nil,
                draftText: nil,
                userHint: hint,
                sourceDesc: imgData == nil ? "快捷指令文本" : "快捷指令截屏"
            )
            if submitted {
                return .result(dialog: IntentDialog(stringLiteral: submitMsg))
            }
            if !cfg.hasValidDirectApi {
                await postLocalNotification(title: "Pollux 提交失败", body: submitMsg)
                return .result(dialog: IntentDialog(stringLiteral: submitMsg))
            }
        }

        let advice = await CopilotAdvisorEngine.shared.requestAdvice(
            imageData: imgData,
            clipboardText: nil,
            draftText: nil,
            userHint: hint,
            sourceDesc: imgData == nil ? "快捷指令文本" : "快捷指令截屏"
        )

        if let advice = advice {
            let firstSuggestion = advice.suggestions.first?.text ?? advice.nextStep
            let targetTag = advice.targetName.isEmpty ? "" : " · 🎯\(advice.targetName)"
            let summary = "【\(advice.backendUsed)\(targetTag)】\(advice.analysis)\n推荐：\(firstSuggestion)\n（已同步到 Pollux 键盘，点地球仪即可直填）"
            await postLocalNotification(
                title: "Pollux 参谋已就绪\(targetTag)（\(advice.suggestions.count) 条）",
                body: firstSuggestion
            )
            return .result(dialog: IntentDialog(stringLiteral: summary))
        } else {
            let err = PolluxSharedStore.shared.loadSnapshot().errorText
            let msg = err.isEmpty ? "参谋未能生成建议，请检查 Pollux 配置。" : err
            await postLocalNotification(title: "Pollux 参谋提示", body: msg)
            return .result(dialog: IntentDialog(stringLiteral: msg))
        }
    }

    private func postLocalNotification(title: String, body: String) async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(
            identifier: "pollux-copilot-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        try? await center.add(request)
    }
}

/// Optional Shortcuts action to quickly switch the active Host target ("切换 Pollux 应对目标").
struct SetCopilotTargetIntent: AppIntent {
    static var title: LocalizedStringResource = "设置 Pollux 应对目标"
    static var description = IntentDescription("切换当前对话对象，供 Pollux Host 读档参谋与自动留档（留空则切为不留档）。")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "目标名称（留空则不留档）")
    var targetName: String?

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let clean = targetName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var cfg = PolluxSharedStore.shared.loadConfig()
        cfg.currentTarget = clean
        if !clean.isEmpty {
            cfg.registerTarget(clean)
        }
        PolluxSharedStore.shared.saveConfig(cfg)
        let msg = clean.isEmpty ? "已切为不留档模式。" : "当前应对目标已切为：\(clean)"
        return .result(dialog: IntentDialog(stringLiteral: msg))
    }
}

struct PolluxShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AnalyzeScreenIntent(),
            phrases: [
                "用 \(.applicationName) 看屏参谋",
                "请 \(.applicationName) 帮我回复",
            ]
        )
        AppShortcut(
            intent: SetCopilotTargetIntent(),
            phrases: [
                "切换 \(.applicationName) 应对目标",
            ]
        )
    }
}

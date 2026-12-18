import PhotosUI
import SwiftUI
import UIKit
import UserNotifications

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var config: CopilotConfig = PolluxSharedStore.shared.loadConfig()
    @State private var snapshot: CopilotSharedSnapshot = PolluxSharedStore.shared.loadSnapshot()
    @State private var hostPortText: String = String(PolluxSharedStore.shared.loadConfig().hostPort)
    @State private var feedbackMessage: String = ""
    @State private var selectedPhotoItem: PhotosPickerItem? = nil
    @State private var testHint: String = ""
    @State private var syncingTargets: Bool = false

    private var routeDescription: String {
        switch (config.hasValidHost, config.hasValidDirectApi) {
        case (true, true):
            return "优先 Pollux Host · 断开回退直连 API"
        case (true, false):
            return "Pollux Host (\(config.hostIp):\(config.hostPort))"
        case (false, true):
            return "手机直连 API (\(config.directApiModel))"
        case (false, false):
            return "未配置（请填 Host IP 或开启直连 API）"
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                // Status Overview
                Section("参谋运行状态") {
                    LabeledContent("模型链路", value: routeDescription)
                    LabeledContent(
                        "当前应对目标",
                        value: config.trimmedCurrentTarget.isEmpty ? "未指定（不留档）" : "🎯 \(config.trimmedCurrentTarget)"
                    )
                    LabeledContent("共享容器", value: PolluxSharedStore.shared.isUsingSharedContainer ? "已就绪" : "Host 中转同步")
                    if !PolluxSharedStore.shared.isUsingSharedContainer {
                        Button {
                            copySyncCodeToKeyboard()
                        } label: {
                            Label("复制配置码给键盘（免费账号只需同步 1 次）", systemImage: "doc.on.doc")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.indigo)
                        .controlSize(.small)
                    }
                    Text("App Group: \(PolluxSharedStore.shared.resolvedAppGroupId)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if !snapshot.statusText.isEmpty {
                        Text("最近状态：\(snapshot.statusText)")
                            .font(.footnote)
                            .foregroundStyle(snapshot.errorText.isEmpty ? .indigo : .red)
                    }
                    if !snapshot.errorText.isEmpty {
                        Text(snapshot.errorText)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                // Current Target & Host Archiving Section
                Section("当前应对目标与 Host 留档") {
                    TextField("输入当前对话对象（如 王经理 / 客户A，留空即不留档）", text: $config.currentTarget)
                        .autocorrectionDisabled()

                    HStack(spacing: 8) {
                        Button("保存目标") {
                            if !config.trimmedCurrentTarget.isEmpty {
                                config.registerTarget(config.trimmedCurrentTarget)
                            }
                            saveConfig(customNotice: config.trimmedCurrentTarget.isEmpty
                                ? "已切为「不留档」模式。"
                                : "已将当前应对目标设为「\(config.trimmedCurrentTarget)」，并同步到键盘。")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button("清除(不留档)") {
                            config.currentTarget = ""
                            saveConfig(customNotice: "已清除当前目标（私密不留档）。")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button(syncingTargets ? "同步中..." : "同步 Host 目标") {
                            syncTargetsFromHost()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(syncingTargets)
                    }

                    if !config.recentTargets.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(config.recentTargets, id: \.self) { name in
                                    let isSelected = config.trimmedCurrentTarget.caseInsensitiveCompare(name) == .orderedSame
                                    Button {
                                        config.currentTarget = name
                                        config.registerTarget(name)
                                        saveConfig(customNotice: "已切换应对目标：\(name)")
                                    } label: {
                                        Text(isSelected ? "🎯 \(name)" : name)
                                            .font(.caption)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(isSelected ? Color.indigo : Color.secondary.opacity(0.18))
                                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                                            .clipShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    Toggle("采纳建议时自动留档到 Host 档案库", isOn: $config.autoArchiveToHost)
                        .onChange(of: config.autoArchiveToHost) { _ in
                            saveConfig(customNotice: config.autoArchiveToHost
                                ? "已开启自动留档：在键盘点「直填/替换」时自动归档到 Host。"
                                : "已关闭自动留档（仍可在键盘手动点「留档」）。")
                        }

                    Text("开启后：敲背面看屏会自动从 Host 读取该目标的历史画像与未完事项；你在键盘点选直填时，会自动回传给 Host 更新该目标档案。也可在 Pollux 键盘左上角一键切换目标。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                // Setup Guide for Keyboard + Back Tap Shortcuts
                Section("两步启用（模型参谋 · 我来操作）") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("1. 开启 Pollux 参谋键盘")
                            .font(.subheadline.bold())
                        Text("设置 → 通用 → 键盘 → 键盘 → 添加新键盘 → Pollux → 点进 Pollux 打开「允许完全访问」（用于联网与同步参谋结果）。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack {
                            Button("打开系统设置") {
                                if let url = URL(string: UIApplication.openSettingsURLString) {
                                    UIApplication.shared.open(url)
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)

                            Button("允许完成通知") {
                                requestNotificationPermission()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .padding(.vertical, 4)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("2. 绑定「轻点背面 / 操作按钮」一键看屏")
                            .font(.subheadline.bold())
                        Text("在 Apple「快捷指令」新建指令：\n  ① 添加动作「截屏」（不存相册）\n  ② 添加动作「Pollux 看屏参谋」并传入截屏\n再去 设置 → 辅助功能 → 触控 → 轻点背面（或操作按钮 / 小白点）绑定该快捷指令即可！")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }

                // Pollux Host Config
                Section("Pollux Host 连接（局域网 / Tailscale）") {
                    Toggle("优先连接电脑端 Pollux Host", isOn: $config.hostEnabled)
                    if config.hostEnabled {
                        TextField("Host IP（如 192.168.1.10 或 Tailscale IP）", text: $config.hostIp)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        TextField("端口（默认 8766）", text: $hostPortText)
                            .keyboardType(.numberPad)
                        TextField("设备 ID（默认 iphone）", text: $config.deviceId)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Toggle("向 Host 发送压缩截图（关闭则仅发离线 OCR，本地模型更省时）", isOn: $config.hostSupportsVision)
                        Toggle("深度思考模式（开=满血思考更准；关=极速快答 ~7 秒）", isOn: $config.deepThinkingEnabled)
                            .onChange(of: config.deepThinkingEnabled) { _ in
                                saveConfig(customNotice: config.deepThinkingEnabled
                                    ? "已切换为「🧠 深度思考」（满血推理，复杂博弈更准）。"
                                    : "已切换为「⚡ 极速快答」（跳过冗长思考，日常秒回）。")
                            }
                    }
                }

                // Direct LLM Fallback Config
                Section("手机直连 API 兜底（OpenAI 兼容）") {
                    Toggle("启用手机直连 API（脱离电脑可用）", isOn: $config.directApiEnabled)
                    if config.directApiEnabled {
                        TextField("API Base URL（如 https://api.openai.com/v1）", text: $config.directApiBaseUrl)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        TextField("模型名（如 gpt-4o-mini / gemini-2.5-flash）", text: $config.directApiModel)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("API Key", text: $config.directApiKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Toggle("发送压缩截图（非多模态模型请关闭）", isOn: $config.directApiSupportsVision)
                    }
                    TextField("参谋风格偏好（可选，如：口语简短、像朋友聊天）", text: $config.copilotPersona)
                }

                Section {
                    Button {
                        if !config.trimmedCurrentTarget.isEmpty {
                            config.registerTarget(config.trimmedCurrentTarget)
                        }
                        saveConfig()
                    } label: {
                        Text("保存配置并同步到 Host")
                            .frame(maxWidth: .infinity)
                            .fontWeight(.semibold)
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        copySyncCodeToKeyboard()
                    } label: {
                        Text("复制配置码给键盘（切键盘点「导入配置」即永久同步）")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    if !feedbackMessage.isEmpty {
                        Text(feedbackMessage)
                            .font(.caption)
                            .foregroundStyle(.blue)
                    }
                }

                // Self-test section
                Section("立即测试参谋（测试结果会自动同步到键盘）") {
                    TextField("可选补充意图（如：礼貌婉拒 / 简短回答）", text: $testHint)

                    PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                        Label("选一张聊天截图测试看屏参谋", systemImage: "photo.on.rectangle")
                    }
                    .onChange(of: selectedPhotoItem) { newItem in
                        guard let item = newItem else { return }
                        saveConfig()
                        Task {
                            if let data = try? await item.loadTransferable(type: Data.self) {
                                await CopilotAdvisorEngine.shared.requestAdvice(
                                    imageData: data,
                                    clipboardText: nil,
                                    draftText: nil,
                                    userHint: testHint,
                                    sourceDesc: "相册截图测试"
                                )
                                snapshot = PolluxSharedStore.shared.loadSnapshot()
                            }
                        }
                    }

                    Button {
                        saveConfig()
                        let clip = UIPasteboard.general.string ?? ""
                        Task {
                            await CopilotAdvisorEngine.shared.requestAdvice(
                                imageData: nil,
                                clipboardText: clip,
                                draftText: nil,
                                userHint: testHint,
                                sourceDesc: "剪贴板测试"
                            )
                            snapshot = PolluxSharedStore.shared.loadSnapshot()
                        }
                    } label: {
                        Label("用当前剪贴板文字测试参谋", systemImage: "doc.on.clipboard")
                    }
                }

                // Latest Advice Preview
                if let advice = snapshot.advice {
                    Section("最新参谋结果（\(advice.backendUsed)\(advice.targetName.isEmpty ? "" : " · 🎯\(advice.targetName)")）") {
                        Text("局势：\(advice.analysis)")
                            .font(.subheadline)
                        if !advice.nextStep.isEmpty {
                            Text("建议操作：\(advice.nextStep)")
                                .font(.subheadline)
                                .foregroundStyle(.teal)
                        }
                        if advice.archivedToHost {
                            Text("✓ 本轮记录已归档到 Pollux Host")
                                .font(.caption)
                                .foregroundStyle(.green)
                        }
                        ForEach(advice.suggestions) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(item.label)
                                        .font(.caption.bold())
                                        .foregroundStyle(.indigo)
                                    Spacer()
                                    Button("复制") {
                                        UIPasteboard.general.string = item.text
                                        feedbackMessage = "已复制「\(item.label)」到剪贴板"
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)

                                    if !config.trimmedCurrentTarget.isEmpty && config.hasValidHost {
                                        Button("留档") {
                                            Task {
                                                let (_, msg) = await CopilotAdvisorEngine.shared.archiveAdoptedReply(
                                                    selectedText: item.text
                                                )
                                                feedbackMessage = msg
                                                snapshot = PolluxSharedStore.shared.loadSnapshot()
                                            }
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.mini)
                                    }
                                }
                                Text(item.text)
                                    .font(.body)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
            .navigationTitle("Pollux 参谋")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("刷新") {
                        refreshFromStoreAndHost()
                    }
                }
            }
            .onAppear {
                refreshFromStoreAndHost()
            }
            .onChange(of: scenePhase) { newPhase in
                if newPhase == .active {
                    refreshFromStoreAndHost()
                }
            }
        }
    }

    private func refreshFromStoreAndHost() {
        config = PolluxSharedStore.shared.loadConfig()
        hostPortText = String(config.hostPort)
        snapshot = PolluxSharedStore.shared.loadSnapshot()
        if config.hasValidHost {
            Task {
                let ok = await CopilotAdvisorEngine.shared.pullLatestStateFromHost()
                if ok {
                    await MainActor.run {
                        config = PolluxSharedStore.shared.loadConfig()
                        snapshot = PolluxSharedStore.shared.loadSnapshot()
                    }
                }
            }
        }
    }

    private func saveConfig(customNotice: String? = nil) {
        config.hostPort = Int(hostPortText.filter { $0.isNumber }) ?? 8766
        config.hostIp = config.hostIp.trimmingCharacters(in: .whitespacesAndNewlines)
        config.deviceId = config.deviceId.trimmingCharacters(in: .whitespacesAndNewlines)
        config.directApiBaseUrl = config.directApiBaseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        config.directApiModel = config.directApiModel.trimmingCharacters(in: .whitespacesAndNewlines)
        config.directApiKey = config.directApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        config.copilotPersona = config.copilotPersona.trimmingCharacters(in: .whitespacesAndNewlines)
        config.currentTarget = config.trimmedCurrentTarget
        PolluxSharedStore.shared.saveConfig(config)
        Task {
            await CopilotAdvisorEngine.shared.pushConfigStateToHost()
        }
        feedbackMessage = customNotice ?? "配置已保存并已同步到 Host。"
    }

    private func copySyncCodeToKeyboard() {
        if !config.trimmedCurrentTarget.isEmpty {
            config.registerTarget(config.trimmedCurrentTarget)
        }
        saveConfig()
        let code = config.exportSyncCode()
        UIPasteboard.general.string = code
        feedbackMessage = "已复制配置码！现在切到 Pollux 键盘点一下「导入配置」即可永久打通（以后改目标/敲背面都自动经 Host 同步）。"
    }

    private func syncTargetsFromHost() {
        saveConfig()
        syncingTargets = true
        Task {
            let (ok, names, err) = await CopilotAdvisorEngine.shared.syncTargetsFromHost()
            await MainActor.run {
                syncingTargets = false
                config = PolluxSharedStore.shared.loadConfig()
                if ok {
                    feedbackMessage = names.isEmpty
                        ? "已连通 Host，但档案库目前还没有历史目标（填一个目标留档一次就会自动建立）。"
                        : "已从 Host 同步 \(names.count) 个目标：\(names.prefix(6).joined(separator: "、"))"
                } else {
                    feedbackMessage = "同步目标失败：\(err)"
                }
            }
        }
    }

    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            DispatchQueue.main.async {
                feedbackMessage = granted
                    ? "已开启通知：轻点背面截屏后，顶部会直接弹出参谋预览。"
                    : "未授予通知权限，仍可直接在 Pollux 键盘中查看同步结果。"
            }
        }
    }
}

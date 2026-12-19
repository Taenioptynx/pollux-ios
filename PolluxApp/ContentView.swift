import PhotosUI
import SwiftUI
import UIKit
import UserNotifications

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var config: CopilotConfig = PolluxSharedStore.shared.loadConfig()
    @State private var snapshot: CopilotSharedSnapshot = PolluxSharedStore.shared.loadSnapshot()
    @State private var hostPortText: String = String(PolluxSharedStore.shared.loadConfig().hostPort)
    @State private var newTargetDraft: String = ""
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
                // 1. Status Overview (read-only view of Keyboard's active target)
                Section("参谋运行状态") {
                    LabeledContent("模型链路", value: routeDescription)
                    LabeledContent(
                        "键盘当前目标",
                        value: config.trimmedCurrentTarget.isEmpty ? "不留档（由键盘切换）" : "🎯 \(config.trimmedCurrentTarget)"
                    )
                    LabeledContent(
                        "键盘可见目标",
                        value: "\(config.activeKeyboardTargets.count) / \(config.recentTargets.count) 个"
                    )
                    LabeledContent("数据通道", value: PolluxSharedStore.shared.isUsingSharedContainer ? "App Group 共享" : "Host 中转同步")

                    if !PolluxSharedStore.shared.isUsingSharedContainer {
                        Button {
                            copySyncCodeToKeyboard()
                        } label: {
                            Label("复制配置码给键盘（免费账号只需同步 1 次）", systemImage: "doc.on.doc")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.indigo)
                    }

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
                    if !feedbackMessage.isEmpty {
                        Text(feedbackMessage)
                            .font(.caption)
                            .foregroundStyle(.blue)
                    }
                }

                // 2. Keyboard Backing Data: Sync Host target catalog & choose which targets appear in Keyboard
                Section {
                    Button {
                        syncTargetsFromHost()
                    } label: {
                        HStack {
                            Label(syncingTargets ? "正在从 Host 同步目标..." : "从 Host 同步全部目标名单", systemImage: "arrow.triangle.2.circlepath")
                            Spacer()
                            Text("共 \(config.recentTargets.count) 个")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(syncingTargets)

                    HStack(spacing: 8) {
                        TextField("手动补充新目标名（可选）", text: $newTargetDraft)
                            .autocorrectionDisabled()
                        Button("添加") {
                            let clean = newTargetDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !clean.isEmpty else { return }
                            config.registerTarget(clean)
                            config.setTargetVisibleInKeyboard(clean, visible: true)
                            newTargetDraft = ""
                            persistSupportData(notice: "已添加「\(clean)」并勾选显示在键盘目标栏。")
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.indigo)
                        .disabled(newTargetDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if config.recentTargets.isEmpty {
                        Text("尚未同步目标：填好下方 Host IP 后点「从 Host 同步全部目标名单」即可拉取档案库联系人。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(config.recentTargets, id: \.self) { name in
                            Toggle(isOn: Binding(
                                get: { config.isTargetVisibleInKeyboard(name) },
                                set: { isOn in
                                    config.setTargetVisibleInKeyboard(name, visible: isOn)
                                    persistSupportData(notice: isOn
                                        ? "已将「\(name)」加入键盘快捷目标栏（同步到 Host）。"
                                        : "已从键盘隐藏「\(name)」（Host 档案保留）。")
                                }
                            )) {
                                HStack(spacing: 6) {
                                    Text(name)
                                    if config.trimmedCurrentTarget.caseInsensitiveCompare(name) == .orderedSame {
                                        Text("当前")
                                            .font(.caption2.bold())
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.indigo.opacity(0.16))
                                            .foregroundStyle(.indigo)
                                            .clipShape(Capsule())
                                    }
                                }
                            }
                        }

                        HStack {
                            Button("全部显示") {
                                config.keyboardTargets = config.recentTargets
                                config.hasCustomKeyboardTargets = true
                                persistSupportData(notice: "已将全部 \(config.recentTargets.count) 个目标放进键盘快捷栏。")
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)

                            Spacer()

                            Button("全部隐藏") {
                                config.keyboardTargets = []
                                config.hasCustomKeyboardTargets = true
                                persistSupportData(notice: "已隐藏全部键盘快捷目标（仅保留不留档）。")
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }

                    Toggle("采纳建议时自动留档到 Host 档案库", isOn: $config.autoArchiveToHost)
                        .onChange(of: config.autoArchiveToHost) { _ in
                            persistLocalSettings(notice: config.autoArchiveToHost
                                ? "已开启自动留档：键盘点直填/替换时自动归档到 Host。"
                                : "已关闭自动留档（仍可在键盘手动点留档）。")
                        }
                } header: {
                    Text("键盘目标白名单（决定键盘里显示谁）")
                } footer: {
                    Text("主 App 只负责同步名单与勾选哪些目标出现在键盘里；日常切换「正在跟谁聊」，直接在微信 Pollux 键盘左上角点 🎯 一步直选，两端互不打架。")
                }

                // 3. Pollux Host Config (every toggle persists immediately on first tap!)
                Section("Pollux Host 连接（局域网 / Tailscale）") {
                    Toggle("优先连接电脑端 Pollux Host", isOn: $config.hostEnabled)
                        .onChange(of: config.hostEnabled) { _ in
                            persistLocalSettings(notice: config.hostEnabled ? "已开启优先连接 Pollux Host。" : "已关闭 Pollux Host 连接。")
                        }
                    if config.hostEnabled {
                        TextField("Host IP（如 176.172.1.17 或 Tailscale IP）", text: $config.hostIp)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        TextField("端口（默认 8766）", text: $hostPortText)
                            .keyboardType(.numberPad)
                        TextField("设备 ID（默认 iphone）", text: $config.deviceId)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Toggle("向 Host 发送压缩截图（关=仅发绿气泡离线 OCR）", isOn: $config.hostSupportsVision)
                            .onChange(of: config.hostSupportsVision) { _ in
                                persistLocalSettings(notice: config.hostSupportsVision
                                    ? "已开启向 Host 发送压缩截图（看图+OCR）。"
                                    : "已切为纯 OCR 极速模式（不传图片）。")
                            }
                        Toggle("深度思考模式（开=满血思考；关=极速快答）", isOn: $config.deepThinkingEnabled)
                            .onChange(of: config.deepThinkingEnabled) { _ in
                                persistLocalSettings(notice: config.deepThinkingEnabled
                                    ? "已切换为「🧠 深度思考」。"
                                    : "已切换为「⚡ 极速快答」。")
                            }
                    }
                }

                // 4. Direct LLM Fallback Config
                Section("手机直连 API 兜底（OpenAI 兼容）") {
                    Toggle("启用手机直连 API（脱离电脑可用）", isOn: $config.directApiEnabled)
                        .onChange(of: config.directApiEnabled) { _ in
                            persistLocalSettings(notice: config.directApiEnabled ? "已开启手机直连 API 兜底。" : "已关闭手机直连 API 兜底。")
                        }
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
                        Toggle("直连 API 发送压缩截图", isOn: $config.directApiSupportsVision)
                            .onChange(of: config.directApiSupportsVision) { _ in
                                persistLocalSettings(notice: config.directApiSupportsVision ? "直连 API 将附带压缩截图。" : "直连 API 仅发送文本/OCR。")
                            }
                    }
                    TextField("参谋风格偏好（可选，如：口语简短、像朋友聊天）", text: $config.copilotPersona)
                }

                // 5. Explicit Save & Sync Code
                Section("保存文本配置与同步键盘") {
                    Button {
                        persistSupportData(notice: "配置已保存并已将键盘目标白名单同步到 Host。")
                    } label: {
                        Text("保存文本设置并同步到 Host")
                            .frame(maxWidth: .infinity)
                            .fontWeight(.semibold)
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        copySyncCodeToKeyboard()
                    } label: {
                        Text("复制配置码给键盘（修改 IP/开关后在键盘点「同步」即可）")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }

                // 6. Setup Guide
                Section("启用引导") {
                    Button("打开系统设置（添加键盘 → 开启允许完全访问）") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                    Button("允许完成通知（敲背面后横幅提示）") {
                        requestNotificationPermission()
                    }
                    Text("轻点背面绑定：在 Apple「快捷指令」新建指令 → ①「截屏」→ ②「Pollux 看屏参谋」（长按选取绑定上一步截屏，关闭运行时显示）→ 设置→辅助功能→触控→轻点背面 绑定。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                // 7. Self-test section
                Section("调试与自测") {
                    TextField("可选补充意图（如：礼貌婉拒 / 简短回答）", text: $testHint)

                    PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                        Label("选一张聊天截图测试看屏参谋", systemImage: "photo.on.rectangle")
                    }
                    .onChange(of: selectedPhotoItem) { newItem in
                        guard let item = newItem else { return }
                        persistLocalSettings(notice: nil)
                        Task {
                            if let data = try? await item.loadTransferable(type: Data.self) {
                                await CopilotAdvisorEngine.shared.requestAdvice(
                                    imageData: data,
                                    clipboardText: nil,
                                    draftText: nil,
                                    userHint: testHint,
                                    sourceDesc: "相册截图测试"
                                )
                                await MainActor.run {
                                    snapshot = PolluxSharedStore.shared.loadSnapshot()
                                }
                            }
                        }
                    }

                    Button {
                        persistLocalSettings(notice: nil)
                        let clip = UIPasteboard.general.string ?? ""
                        Task {
                            await CopilotAdvisorEngine.shared.requestAdvice(
                                imageData: nil,
                                clipboardText: clip,
                                draftText: nil,
                                userHint: testHint,
                                sourceDesc: "剪贴板测试"
                            )
                            await MainActor.run {
                                snapshot = PolluxSharedStore.shared.loadSnapshot()
                            }
                        }
                    } label: {
                        Label("用当前剪贴板文字测试参谋", systemImage: "doc.on.clipboard")
                    }
                }

                // 8. Latest Advice Preview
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
                                    .buttonStyle(.borderless)
                                    .font(.caption)
                                }
                                Text(item.text)
                                    .font(.body)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
            .navigationTitle("Pollux 设置台")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("刷新") {
                        refreshHostReadOnlyState()
                    }
                }
            }
            .onAppear {
                loadInitialLocalConfig()
                refreshHostReadOnlyState()
            }
            .onChange(of: scenePhase) { newPhase in
                if newPhase == .active {
                    refreshHostReadOnlyState()
                }
            }
        }
    }

    private func loadInitialLocalConfig() {
        config = PolluxSharedStore.shared.loadConfig()
        hostPortText = String(config.hostPort)
        snapshot = PolluxSharedStore.shared.loadSnapshot()
    }

    /// Saves ONLY local App settings immediately (called by every Toggle so switches NEVER bounce back).
    private func persistLocalSettings(notice: String?) {
        config.hostPort = Int(hostPortText.filter { $0.isNumber }) ?? 8766
        config.hostIp = config.hostIp.trimmingCharacters(in: .whitespacesAndNewlines)
        config.deviceId = config.deviceId.trimmingCharacters(in: .whitespacesAndNewlines)
        config.directApiBaseUrl = config.directApiBaseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        config.directApiModel = config.directApiModel.trimmingCharacters(in: .whitespacesAndNewlines)
        config.directApiKey = config.directApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        config.copilotPersona = config.copilotPersona.trimmingCharacters(in: .whitespacesAndNewlines)
        PolluxSharedStore.shared.saveConfig(config)
        if let n = notice {
            feedbackMessage = n
        }
    }

    /// Saves settings AND pushes the keyboard target whitelist to Host (NEVER clobbers Keyboard's active target).
    private func persistSupportData(notice: String?) {
        persistLocalSettings(notice: notice)
        Task {
            await CopilotAdvisorEngine.shared.pushSupportDataToHost()
        }
    }

    /// Pulls ONLY Host-owned state (latest advice snapshot, Keyboard's active target, full target list)
    /// without overwriting the user's local Toggle states or TextField edits!
    private func refreshHostReadOnlyState() {
        snapshot = PolluxSharedStore.shared.loadSnapshot()
        guard config.hasValidHost else { return }
        Task {
            let ok = await CopilotAdvisorEngine.shared.pullLatestStateFromHost()
            if ok {
                let latest = PolluxSharedStore.shared.loadConfig()
                let latestSnap = PolluxSharedStore.shared.loadSnapshot()
                await MainActor.run {
                    config.currentTarget = latest.currentTarget
                    config.recentTargets = latest.recentTargets
                    if latest.hasCustomKeyboardTargets && !config.hasCustomKeyboardTargets {
                        config.keyboardTargets = latest.keyboardTargets
                        config.hasCustomKeyboardTargets = true
                    }
                    snapshot = latestSnap
                }
            }
        }
    }

    private func copySyncCodeToKeyboard() {
        persistSupportData(notice: nil)
        let code = config.exportSyncCode()
        UIPasteboard.general.string = code
        feedbackMessage = "已复制配置码！切到 Pollux 键盘点「导入配置」或「同步」即刻生效。"
    }

    private func syncTargetsFromHost() {
        persistLocalSettings(notice: nil)
        syncingTargets = true
        Task {
            let (ok, names, err) = await CopilotAdvisorEngine.shared.syncTargetsFromHost()
            let updated = PolluxSharedStore.shared.loadConfig()
            await MainActor.run {
                syncingTargets = false
                config.recentTargets = updated.recentTargets
                if ok {
                    feedbackMessage = names.isEmpty
                        ? "已连通 Host，但档案库目前还没有历史目标。"
                        : "已从 Host 同步 \(names.count) 个目标，请勾选希望出现在键盘里的常用目标。"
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

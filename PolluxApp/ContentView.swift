import PhotosUI
import SwiftUI
import UIKit
import UserNotifications

struct ContentView: View {
    @State private var config: CopilotConfig = PolluxSharedStore.shared.loadConfig()
    @State private var snapshot: CopilotSharedSnapshot = PolluxSharedStore.shared.loadSnapshot()
    @State private var hostPortText: String = String(PolluxSharedStore.shared.loadConfig().hostPort)
    @State private var feedbackMessage: String = ""
    @State private var selectedPhotoItem: PhotosPickerItem? = nil
    @State private var testHint: String = ""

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
                    LabeledContent("共享容器", value: PolluxSharedStore.shared.isUsingSharedContainer ? "已就绪" : "降级本地")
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
                        saveConfig()
                    } label: {
                        Text("保存配置并同步到 Pollux 键盘")
                            .frame(maxWidth: .infinity)
                            .fontWeight(.semibold)
                    }
                    .buttonStyle(.borderedProminent)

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
                    Section("最新参谋结果（\(advice.backendUsed)）") {
                        Text("局势：\(advice.analysis)")
                            .font(.subheadline)
                        if !advice.nextStep.isEmpty {
                            Text("建议操作：\(advice.nextStep)")
                                .font(.subheadline)
                                .foregroundStyle(.teal)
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
            .onAppear {
                config = PolluxSharedStore.shared.loadConfig()
                hostPortText = String(config.hostPort)
                snapshot = PolluxSharedStore.shared.loadSnapshot()
            }
        }
    }

    private func saveConfig() {
        config.hostPort = Int(hostPortText.filter { $0.isNumber }) ?? 8766
        config.hostIp = config.hostIp.trimmingCharacters(in: .whitespacesAndNewlines)
        config.deviceId = config.deviceId.trimmingCharacters(in: .whitespacesAndNewlines)
        config.directApiBaseUrl = config.directApiBaseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        config.directApiModel = config.directApiModel.trimmingCharacters(in: .whitespacesAndNewlines)
        config.directApiKey = config.directApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        config.copilotPersona = config.copilotPersona.trimmingCharacters(in: .whitespacesAndNewlines)
        PolluxSharedStore.shared.saveConfig(config)
        feedbackMessage = "配置已保存，Pollux 键盘和快捷指令已同步。"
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
